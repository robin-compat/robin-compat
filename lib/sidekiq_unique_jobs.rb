# frozen_string_literal: true

require "sidekiq"

# sidekiq-unique-jobs' interface, so an app's initializer that configures
# it keeps working once the gem (which depends on the real Sidekiq) is
# gone. Its lock options work on Robin's unique jobs: see
# Robin::Compat::UniqueJobs.
module SidekiqUniqueJobs
  class << self
    # The settings robin-compat follows: enabled (false turns locks off, as
    # apps do in tests) and lock_ttl (the time to live of locks without one
    # of their own). Others are kept and ignored.
    def config = Robin::Compat::UniqueJobs.config

    def configure = yield(config)

    # Runs the block with these settings (enabled: true, say, as apps'
    # tests turn locks on for one test), and then the ones it had.
    def use_config(settings)
      old = settings.to_h { |name, _| [name, config.public_send(name)] }
      begin
        settings.each { |name, value| config.public_send(:"#{name}=", value) }
        yield
      ensure
        old.each { |name, value| config.public_send(:"#{name}=", value) }
      end
    end

    # Where it logs: Sidekiq's logger, as the gem's is by default.
    def logger = Sidekiq.logger

    # The callbacks for lock events (on.duplicate, on.lock_failed and the
    # rest), which an app's initializer sets. They're kept, so it runs,
    # but Robin's unique jobs don't call them, which is logged.
    def reflect
      yield reflections
      logger.warn("sidekiq-unique-jobs' reflections (SidekiqUniqueJobs.reflect) aren't called on Robin")
    end

    def reflections = @reflections ||= Reflections.new
  end

  # The callbacks SidekiqUniqueJobs.reflect was given, by event.
  class Reflections
    attr_reader :handlers

    def initialize
      @handlers = {}
    end

    def method_missing(name, *args, &block)
      (block && args.empty?) ? @handlers[name] = block : super
    end

    def respond_to_missing?(*) = true
  end

  # The base of a conflict strategy an app adds
  # (SidekiqUniqueJobs.config.add_strategy) and names with on_conflict:
  # its #call runs with the job (+item+) that a held lock dropped.
  module OnConflict
    class Strategy
      attr_reader :item, :redis_pool

      def initialize(item, redis_pool = nil)
        @item = item
        @redis_pool = redis_pool
      end

      def call = raise(NotImplementedError, "needs to be implemented in child class")

      def replace? = false
    end
  end

  # The arguments that make a job (a job hash) unique: its class's lock
  # arguments (see Robin::Compat::UniqueJobs.lock_args), or all of them
  # for a class that isn't a Sidekiq job.
  module LockArgs
    # mutant:disable -- `const_get` on LockArgs instead of Object finds
    # the same constants, as LockArgs has none of its own.
    def self.call(item)
      klass = Object.const_get(item.fetch("class").to_s)
      args = item.fetch("args")
      klass.respond_to?(:robin_sidekiq_options) ? Robin::Compat::UniqueJobs.lock_args(klass, args) : args
    end
  end

  # A job hash's lock digest: Robin's, from its class, queue and lock
  # arguments, leaving the queue out where the job hash or its class sets
  # unique_across_queues (as runtime locks do).
  module LockDigest
    # mutant:disable -- `const_get` on LockDigest instead of Object finds
    # the same constants, as LockDigest has none of its own.
    def self.call(item)
      name = item.fetch("class").to_s
      klass = Object.const_get(name)
      options = klass.respond_to?(:robin_sidekiq_options) ? klass.robin_sidekiq_options.merge(item) : item
      queue = options["unique_across_queues"] ? nil : item.fetch("queue", "default")
      Robin::Unique.digest(name, queue, item.fetch("args"))
    end
  end

  # The locks, by their digests.
  class Digests
    # How many keys a SCAN looks at, as the gem's default.
    DEFAULT_COUNT = 1_000

    def initialize(config: Robin.config)
      @config = config
    end

    # Deletes the locks whose digests match +pattern+ (a glob: "*" for
    # all of them), +count+ keys a SCAN at a time, and returns how many.
    def delete_by_pattern(pattern, count: DEFAULT_COUNT)
      deleted = 0
      @config.redis do |c|
        [@config.key("unique", pattern), @config.key("uniquejobs", pattern)].each do |match|
          cursor = "0"
          loop do
            cursor, keys = c.call("SCAN", cursor, "MATCH", match, "COUNT", count)
            deleted += c.call("DEL", *keys) unless keys.empty?
            break if cursor == "0"
          end
        end
      end
      deleted
    end
  end

  class UniqueJobError < StandardError; end

  # What a job whose twin is running raises, with on_conflict raise (on
  # the server), so it's retried.
  class Conflict < UniqueJobError
    def initialize(item)
      super("Item with the key: #{item["lock_digest"]} is already scheduled or processing")
    end
  end

  # Releases a job's locks (a job hash, with its class, queue and
  # arguments): the one it took as it was pushed and the one it takes
  # while it runs. unlock releases them only while that job (its jid)
  # holds them, delete! whatever job does.
  module Unlockable
    class << self
      def unlock(item) = release(item) { |key| ["EVAL", Robin::Compat::UniqueJobs::RELEASE, 1, key, item.fetch("jid")] }

      def delete!(item) = release(item) { |key| ["DEL", key] }

      private

      # mutant:disable -- `const_get` on Unlockable instead of Object
      # finds the same constants, as Unlockable has none of its own.
      def release(item)
        config = Robin.config
        klass = Object.const_get(item.fetch("class").to_s)
        queue = item.fetch("queue", "default").to_s
        keys = [Robin::Unique.lock_key(config, Robin::Unique.digest(klass.name, queue, item.fetch("args"))),
          Robin::Compat::UniqueJobs.runtime_key(config, klass, item.merge({"class" => klass.name}), queue)]
        config.redis { |c| keys.sum { |key| c.call(*yield(key)) } }.positive?
      end
    end
  end

  # What the gem's testing file (sidekiq_unique_jobs/testing) adds to
  # Sidekiq's fake mode: clearing a class's jobs releases their locks,
  # and clearing all jobs deletes every lock, so a job a test pushed
  # doesn't keep a later test's twin out.
  module Testing
    # On job classes.
    module Clear
      def clear
        jobs.each { |job| Unlockable.unlock(job) }
        super
      end
    end

    # On Sidekiq::Job (and Sidekiq::Worker).
    module ClearAll
      def clear_all
        super
        Digests.new.delete_by_pattern("*", count: 10_000)
      end
    end
  end

  # Robin takes and releases the locks itself, so the gem's client
  # middleware does nothing, and so does its server middleware in Robin's
  # server. Under Sidekiq::Testing, where Robin's server middleware
  # doesn't run (a test adds this to Sidekiq::Testing.server_middleware,
  # or calls it), the server middleware releases the lock taken at push
  # and takes the one a job holds while it runs, as Robin's server does.
  module Middleware
    class Client
      def call(*) = yield
    end

    class Server
      # mutant:disable -- the tests always have Sidekiq::Testing loaded,
      # so whether it's defined can't be told apart in them.
      def call(job, item, queue, &)
        return yield unless defined?(Sidekiq::Testing) && Sidekiq::Testing.enabled?

        run([Robin::Unique::ServerMiddleware, Robin::Compat::UniqueJobs::RuntimeLock], job, item, queue, &)
      end

      private

      # mutant:disable -- neither middleware's applies? reads the job, so
      # passing it or not is the same.
      def run(middlewares, job, item, queue, &block)
        middleware, *rest = middlewares
        return yield unless middleware
        return run(rest, job, item, queue, &block) unless middleware.applies?(job, item, queue)

        instance = middleware.new
        instance.config = Robin.config
        instance.call(job, item, queue) { run(rest, job, item, queue, &block) }
      end
    end
  end

  module Server
    def self.configure(_config)
    end
  end
end
