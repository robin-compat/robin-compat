# frozen_string_literal: true

module Sidekiq
  # Include in a class to make it a job, as with Sidekiq. It's a Robin job
  # (Robin::Job) underneath, so Robin's own options work too.
  #
  #   class HardJob
  #     include Sidekiq::Job
  #     sidekiq_options queue: "critical", retry: 5
  #     sidekiq_retry_in { |count, exception, job| 10 * (count + 1) }
  #
  #     def perform(name, count)
  #     end
  #   end
  module Job
    @default_options = {"retry" => true, "queue" => "default"}.freeze

    # Sidekiq's retry backoff, as Robin's config.retry_backoff takes it.
    RETRY_BACKOFF = lambda do |failures, _exception, _job, custom|
      count = failures - 1
      (custom || ((count**4) + 15)) + rand(10 * (count + 1))
    end

    class << self
      # Options every job class starts from (Sidekiq.default_job_options).
      attr_reader :default_options

      def default_options=(options)
        @default_options = options.to_h { |k, v| [k.to_s, v] }.freeze
      end

      # When a job pushed with +interval+ runs, as Sidekiq works it out:
      # +interval+ seconds from Time.now (which apps' tests freeze), or an
      # epoch time. nil when that isn't later than now: Sidekiq pushes such
      # a job to its queue at once.
      def at(interval)
        interval = interval.to_f
        now = Time.now.to_f
        at = (interval < 1_000_000_000) ? now + interval : interval
        at if at > now
      end

      def included(base)
        base.include(Robin::Job)
        base.include(InstanceMethods)
        base.extend(ClassMethods)
      end

      # What a sidekiq_retry_in block's answer means: a positive number of
      # seconds (Strings too), :discard or :kill; anything else is the
      # default backoff (nil).
      def retry_delay(answer)
        return answer if answer == :discard || answer == :kill

        seconds = answer.to_i if answer.respond_to?(:to_i)
        seconds if seconds&.positive?
      end

      # Sidekiq stringifies option keys, and the keys of Hash values.
      def stringify(options)
        options.map { |k, v| [k.to_s, (Hash === v) ? v.transform_keys(&:to_s) : v] }.to_h
      end

      # The options +klass+ and its superclasses set, with their values as
      # given (Robin's options keep Symbols as Strings, the shape they have
      # in a job), as Sidekiq keeps them: from Sidekiq 8.0, the keys of Hash
      # values stringified too.
      def options_as_given(klass)
        given = klass.ancestors.reverse_each.filter_map { |ancestor| ancestor.instance_variable_get(:@sidekiq_options_given) }.reduce({}, :merge)
        Sidekiq.compatible_before?("8.0") ? given : stringify(given)
      end
    end

    # Methods a job instance has that take precedence over Robin::Job's
    # (sidekiq/batch adds +batch+ and +valid_within_batch?+).
    module InstanceMethods
      def sidekiq_options_hash = self.class.sidekiq_options_hash
    end

    module ClassMethods
      # Robin's come after these, however the class gets them: even when
      # these are extended first (as ActiveSupport::Concern's
      # append_features does, which GitLab extends Sidekiq::Job with), so
      # a module an app prepends to these (GitLab's check on
      # perform_async) still comes first.
      include Robin::Job::ClassMethods

      def sidekiq_options(opts = nil)
        given = opts.to_h # Sidekiq takes nil as no options
        (@sidekiq_options_given ||= {}).merge!(given.transform_keys(&:to_s))
        opts = Job.stringify(given)
        # A pool (a shard's Redis) and a client class stay with the class
        # rather than the job.
        @sidekiq_pool = opts.delete("pool") if opts.key?("pool")
        @sidekiq_client_class = opts.delete("client_class") if opts.key?("client_class")
        # Sidekiq encrypts the last argument only.
        opts["encrypt"] = "last" if opts["encrypt"]
        robin_options(opts)
        Robin::Compat::UniqueJobs.check(self, opts)
        get_sidekiq_options
      end

      # The class's options as Sidekiq gives them: their values as given
      # (:low, not "low"), the keys of Hash values too before Sidekiq 8.0,
      # over the defaults. Sidekiq keeps them in the sidekiq_options_hash
      # class attribute, which apps' tests read too.
      def get_sidekiq_options = robin_sidekiq_options.merge(Job.options_as_given(self))

      def sidekiq_options_hash = get_sidekiq_options

      # The class's options as Robin reads them (Symbols as Strings, the
      # shape they have in a job), which robin-compat's own code reads.
      def robin_sidekiq_options
        options = Robin::Compat::UniqueJobs.untranslated { robin_options }
        pool = sidekiq_pool
        pool ? options.merge({"pool" => pool}) : options
      end

      # A class without options of its own (or inherited) has
      # Sidekiq.default_job_options rather than Robin's defaults. Robin
      # pushes its jobs with these, and Robin's unique options for a
      # sidekiq-unique-jobs lock (see Robin::Compat::UniqueJobs).
      def robin_options(opts = nil)
        options = Robin::Compat::UniqueJobs.untranslated { super }
        options = Job.default_options if options.equal?(Robin::Job::DEFAULT_OPTIONS)
        opts ? options : Robin::Compat::UniqueJobs.options(options)
      end

      def sidekiq_pool = @sidekiq_pool || (superclass.sidekiq_pool if superclass.respond_to?(:sidekiq_pool))

      # The client class its jobs are pushed with (sidekiq_options
      # client_class:, Sidekiq::TransactionAwareClient, say), if any.
      def sidekiq_client_class = @sidekiq_client_class || (superclass.sidekiq_client_class if superclass.respond_to?(:sidekiq_client_class))

      # The block gets (retry count, exception, job): the count is 0 the
      # first time the job fails.
      def sidekiq_retry_in(&block)
        @sidekiq_retry_in_block = block
      end

      # Robin's retry hook: the sidekiq_retry_in block, as it is when a
      # job fails (which a test may stub, as GitLab's do), else Robin's
      # own.
      def robin_retry_in_block
        block = sidekiq_retry_in_block
        return super unless block

        ->(failures, exception, job) { Job.retry_delay(block.call(failures - 1, exception, job)) }
      end

      def sidekiq_retry_in_block
        @sidekiq_retry_in_block || (superclass.sidekiq_retry_in_block if superclass.respond_to?(:sidekiq_retry_in_block))
      end

      # The block gets (job, exception); returning :discard skips the dead
      # set.
      def sidekiq_retries_exhausted(&) = robin_retries_exhausted(&)

      def sidekiq_retries_exhausted_block = robin_retries_exhausted_block

      def queue_as(queue) = sidekiq_options({"queue" => queue})

      def set(options) = Setter.new(self, options)

      # Through the setter, as Sidekiq's goes (an app may prepend to
      # Setter#perform_async alone, as GitLab routes its jobs so).
      def perform_async(*) = Setter.new(self, {}).perform_async(*)

      def perform_in(interval, *) = Setter.new(self, {}).perform_in(interval, *)
      alias_method :perform_at, :perform_in

      def perform_inline(*) = Setter.new(self, {}).perform_inline(*)
      alias_method :perform_sync, :perform_inline

      def perform_bulk(args, **) = Setter.new(self, {}).perform_bulk(args, **)

      def delay(*) = raise(ArgumentError, "Do not call .delay on a Sidekiq::Job class, call .perform_async")

      def delay_for(*) = raise(ArgumentError, "Do not call .delay_for on a Sidekiq::Job class, call .perform_in")

      def delay_until(*) = raise(ArgumentError, "Do not call .delay_until on a Sidekiq::Job class, call .perform_at")

      def client_push(item)
        item = item.transform_keys(&:to_s)
        pool = item.delete("pool") || sidekiq_pool
        client_class = item.delete("client_class") || sidekiq_client_class || Client
        client_class.new(pool: pool).push(item)
      end

      def build_client = (sidekiq_client_class || Client).new(pool: sidekiq_pool)

      # A job's uniqueness: the digest covers its class, queue and what
      # sidekiq_unique_context returns (the class may define it, given the
      # job), else the arguments its sidekiq-unique-jobs lock names (all of
      # them, without one).
      def robin_unique_args(args)
        return Robin::Compat::UniqueJobs.lock_args(self, args) unless respond_to?(:sidekiq_unique_context)

        sidekiq_unique_context({"class" => name, "queue" => robin_sidekiq_options["queue"], "args" => args})
      end
    end

    # Per-push options: HardJob.set(queue: "low", wait: 30).perform_async(1)
    class Setter
      # mutant:disable -- skipping set for no options only saves
      # allocations (a class's perform_async makes one with none, for
      # every job): set with none changes nothing.
      def initialize(klass, options)
        @klass = klass
        @options = {}
        set(options) unless options.empty?
      end

      # +wait_until+ (or +wait+) is resolved now, as Sidekiq resolves it (so
      # a reused setter keeps its time); +sync: true+ runs the job inline.
      def set(options)
        options = Job.stringify(options)
        interval = options.delete("wait_until") || options.delete("wait")
        @options.merge!(options)
        at(interval) # (nil, without either, is no later than now)
      end

      def perform_async(*args)
        return perform_inline(*args) if @options["sync"]

        @klass.client_push(@options.merge({"class" => @klass, "args" => args}))
      end

      def perform_in(interval, *) = at(interval).perform_async(*)
      alias_method :perform_at, :perform_in

      # Runs the job now, in this thread, through the client and server
      # middleware and a JSON round trip, as Sidekiq does. Returns true, or
      # nil when a middleware stopped it. The arguments aren't checked for
      # JSON-native types, as in Sidekiq 8.0 (8.1 checks them): the round
      # trip turns a Symbol into a String, say.
      def perform_inline(*args)
        client = Robin::Client.new
        # normalize leaves out "sync".
        item = client.normalize(@options.except("pool").merge({"class" => @klass, "args" => []}))
        item["args"] = args
        config = Robin.config
        # (Client middleware gets the class itself, as on Sidekiq.)
        pushed = config.client_middleware.invoke(@klass, item, item.fetch("queue"), config.redis_pool) { item }
        return unless pushed

        job = Robin.load_json(Robin.dump_json(item))
        instance = Object.const_get(job.fetch("class")).new
        instance.jid = job.fetch("jid")
        instance.robin_payload = job
        ran = config.server_middleware.invoke(instance, job, job.fetch("queue")) do
          instance.perform(*job.fetch("args"))
          true
        end
        true if ran
      end
      alias_method :perform_sync, :perform_inline

      # +options+ as Client#push_bulk takes them (batch_size, at,
      # spread_interval), over the setter's.
      def perform_bulk(args, **options)
        Client.new(pool: @options["pool"] || @klass.sidekiq_pool)
          .push_bulk(@options.except("pool").merge(options, {"class" => @klass, "args" => args}))
      end

      private

      # Sets when the job runs, as Sidekiq's setter does: a time that isn't
      # later than now leaves it as it was.
      def at(interval)
        at = Job.at(interval)
        @options["at"] = at if at
        self
      end
    end
  end

  # Sidekiq's older name for Sidekiq::Job.
  Worker = Job
end
