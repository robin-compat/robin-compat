# frozen_string_literal: true

require "digest/sha2"

module Robin
  module Compat
    # sidekiq-unique-jobs' options, on Robin's unique jobs:
    #
    #   sidekiq_options lock: :until_executed, lock_ttl: 3600, lock_args_method: ->(args) { args.first(1) }
    #
    # A lock taken when a job is pushed is a Robin unique lock, released
    # when the job succeeds (until_executed, until_expired) or starts
    # (until_executing, until_and_while_executing). While a job holds it,
    # a push of the same class, queue and lock arguments is dropped. A
    # lock taken while a job runs (while_executing,
    # until_and_while_executing) drops a job whose twin is running.
    #
    # As in sidekiq-unique-jobs, Active Job jobs aren't made unique: their
    # job hash has a new job_id every time. Robin's own unique_for makes
    # them unique.
    module UniqueJobs
      # When a lock taken at push is released: as Robin's unique_until.
      RELEASES = {
        "until_executed" => "success", "until_expired" => "success",
        "until_executing" => "start", "until_and_while_executing" => "start"
      }.freeze

      # Lock types that also lock while the job runs.
      RUNTIME = %w[while_executing until_and_while_executing].freeze

      # The conflict strategies robin-compat follows, for a push whose lock
      # another job holds (client) and a job whose twin is running
      # (server).
      FOLLOWED = {"client" => %w[log replace], "server" => %w[log]}.freeze

      # How long a lock lasts without a lock_ttl (sidekiq-unique-jobs' never
      # expire on their own; Robin's always do).
      DEFAULT_TTL = 30 * 86_400

      # How long a runtime lock outlives a process that died holding it,
      # without a lock_ttl.
      RUNTIME_TTL = 3_600

      # Releases a runtime lock if this job still holds it.
      # Set while Robin reads a class's options to build or store others
      # (its superclass's, or its own before a change): those are left
      # untranslated, so no class keeps another's lock options.
      UNTRANSLATED = :robin_compat_untranslated

      RELEASE = <<~LUA
        if redis.call("GET", KEYS[1]) == ARGV[1] then return redis.call("DEL", KEYS[1]) end
        return 0
      LUA

      # SidekiqUniqueJobs.config: the settings robin-compat follows
      # (enabled, lock_ttl), and any other, which it keeps and ignores
      # (the reaper's, say).
      class Config
        attr_accessor :enabled, :lock_ttl

        def initialize
          @enabled = true
          @other = {}
        end

        def method_missing(name, *args)
          setting = name.to_s
          writer = setting.end_with?("=")
          super unless args.size == (writer ? 1 : 0)
          writer ? @other[setting.chomp("=")] = args.first : @other[setting]
        end

        def respond_to_missing?(*) = true
      end

      class << self
        def config = @config ||= Config.new

        def enabled? = config.enabled

        # Runs the block with options read untranslated (see UNTRANSLATED).
        def untranslated
          outer = Thread.current[UNTRANSLATED]
          Thread.current[UNTRANSLATED] = true
          yield
        ensure
          Thread.current[UNTRANSLATED] = outer
        end

        # Is this thread reading options untranslated?
        # mutant:disable -- Thread#[]= with nil removes the key, so reading
        # it and asking key? always agree.
        def untranslated? = Thread.current[UNTRANSLATED]

        # +options+ (a job class's, as Robin keeps them: values that were
        # Symbols are Strings) with Robin's unique options for its lock,
        # when it takes one as it's pushed and the class sets none of
        # Robin's own.
        def options(options)
          release = RELEASES[options["lock"]]
          return options unless release && enabled? && !options.key?("unique_for") && !untranslated?

          options.merge({"unique_for" => ttl(options) || DEFAULT_TTL, "unique_until" => release})
        end

        # The lock's time to live in seconds: lock_ttl, lock_expiration or
        # SidekiqUniqueJobs.config.lock_ttl (nil for none, or one Robin
        # can't use: a Proc).
        def ttl(options)
          ttl = options["lock_ttl"] || options["lock_expiration"] || config.lock_ttl
          Float(ttl) if ttl.is_a?(Numeric) || ttl.instance_of?(String)
        end

        # The arguments of +args+ that make +klass+'s job unique, as
        # sidekiq-unique-jobs picks them: with lock_args_method (or
        # unique_args_method), a Proc or the name of a class method, or the
        # class's lock_args (or unique_args) method; else all of them.
        def lock_args(klass, args)
          options = klass.robin_sidekiq_options
          return args unless options.key?("lock")

          method = options["lock_args_method"] || options["unique_args_method"] ||
            %i[lock_args unique_args].find { |name| klass.respond_to?(name) }
          case method
          when Proc then method.call(args)
          when Symbol, String then klass.respond_to?(method) ? klass.public_send(method, args) : args
          else args
          end
        end

        # Whether +lock+ is one of sidekiq-unique-jobs' lock types.
        def lock_type?(lock) = RELEASES.key?(lock.to_s) || RUNTIME.include?(lock.to_s)

        # The strategies for a push whose lock another job holds, and for
        # a job whose twin is running, that +options+ set: on_conflict (one
        # for both, or a Hash of client and server), then
        # on_client_conflict and on_server_conflict.
        def conflicts(options)
          conflict = options["on_conflict"]
          both = conflict.instance_of?(Hash) ? conflict.transform_keys(&:to_s) : {"client" => conflict, "server" => conflict}
          {"client" => options["on_client_conflict"] || both["client"], "server" => options["on_server_conflict"] || both["server"]}
        end

        # Does a push of a job with +options+ replace the job holding its
        # lock (sidekiq-unique-jobs' replace strategy)?
        def replace?(options) = conflicts(options).fetch("client").to_s == "replace"

        # Warns, on +klass+'s definition, about lock options robin-compat
        # doesn't follow as sidekiq-unique-jobs does.
        def check(klass, options)
          lock = options["lock"]
          return unless lock

          problems = []
          problems << "lock #{lock.inspect} isn't one of sidekiq-unique-jobs' lock types, so no lock is taken" unless lock_type?(lock)
          problems << "an until_expired lock is released when the job succeeds, not when its lock_ttl ends" if lock.to_s == "until_expired"
          conflicts(options).each do |side, strategy|
            next if strategy.nil? || FOLLOWED.fetch(side).include?(strategy.to_s)

            problems << "#{side} conflict strategy #{strategy.inspect} isn't followed: a duplicate is dropped"
          end
          %w[unique_across_queues unique_across_workers].each do |across|
            problems << "#{across} isn't followed: jobs are unique by class, queue and arguments" if options[across]
          end
          problems << "a lock_ttl Proc isn't followed: the lock lasts 30 days" if options["lock_ttl"].instance_of?(Proc)
          problems.each { |problem| Robin.logger.warn("#{klass}: sidekiq-unique-jobs' #{problem}") }
        end

        # Warns that an Active Job class's lock makes it no more unique than
        # sidekiq-unique-jobs did.
        def check_active_job(klass, options)
          return unless options.key?("lock")

          Robin.logger.warn("#{klass}: sidekiq-unique-jobs doesn't make Active Job jobs unique (each has a new job_id), " \
            "and neither does robin-compat; robin_options unique_for: does")
        end

        # The key of the runtime lock of a job of +klass+ with +payload+.
        def runtime_key(config, klass, payload, queue)
          digest = Digest::SHA256.hexdigest(Robin.dump_json([payload.fetch("class"), queue, lock_args(klass, payload.fetch("args"))]))
          config.key("uniquejobs", digest, "run")
        end
      end

      # sidekiq-unique-jobs' replace strategy, on Robin's unique jobs: before
      # a push whose class replaces (on_conflict or on_client_conflict
      # :replace) takes the lock its lock option gives it, the job holding
      # it, if it's waiting (in its queue, the schedule or the retries), is
      # deleted and the lock released. A holder that isn't waiting (it's
      # running, say) keeps the lock, so the push is dropped, as the gem
      # drops it.
      module Replace
        def call(job_class, payload, queue, redis)
          # (Robin's unique jobs see only jobs that take a lock: one with a
          # lock option took sidekiq-unique-jobs', and one without, Robin's
          # own unique_for, which doesn't replace.)
          replace(job_class, payload, queue) if payload.key?("lock") && UniqueJobs.replace?(payload)
          super
        end

        private

        def replace(job_class, payload, queue)
          key = Unique.lock_key(config, Unique.digest(job_class, queue, payload.fetch("args")))
          holder = redis { |c| c.call("GET", key) }
          return unless holder

          waiting = [Queue.new(queue, config:), ScheduledSet.new(config:), RetrySet.new(config:)].lazy.filter_map { |jobs| jobs.find_job(holder) }.first
          return unless waiting&.delete

          redis { |c| c.call("EVAL", RELEASE, 1, key, holder) }
          # A bulk push claimed its locks ahead (see Robin::Unique.claiming):
          # this job claims its lock again.
          Thread.current[Unique::CLAIMS]&.delete(payload)
        end
      end
      Unique::ClientMiddleware.prepend(Replace)

      # The lock a while_executing (or until_and_while_executing) job takes
      # as it runs: a job whose twin (same class, queue and lock arguments)
      # is running is dropped, as sidekiq-unique-jobs drops it.
      class RuntimeLock
        include Robin::Middleware::ConfigAware
        include Robin::Middleware::Stateless

        def self.applies?(_job, payload, _queue) = RUNTIME.include?(payload["lock"]) && UniqueJobs.enabled?

        def call(job, payload, queue)
          key = UniqueJobs.runtime_key(config, job.class, payload, queue)
          jid = payload.fetch("jid")
          ttl = UniqueJobs.ttl(payload) || RUNTIME_TTL
          unless redis { |c| c.call("SET", key, jid, "NX", "PX", Integer(ttl * 1000)) }
            logger.info { "dropped #{job.class} jid=#{jid}: a job with the same lock is running (sidekiq-unique-jobs' #{payload.fetch("lock")})" }
            return
          end

          begin
            yield
          ensure
            redis { |c| c.call("EVAL", RELEASE, 1, key, jid) }
          end
        end
      end
    end
  end
end
