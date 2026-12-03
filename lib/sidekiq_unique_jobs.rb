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

  # Robin takes the locks itself, so the gem's middleware does nothing.
  module Middleware
    class Client
      def call(*) = yield
    end

    class Server
      def call(*) = yield
    end
  end

  module Server
    def self.configure(_config)
    end
  end
end
