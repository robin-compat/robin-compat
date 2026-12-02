# frozen_string_literal: true

require "sidekiq"

module Sidekiq
  # sidekiq-throttled's interface, on Robin's limiters:
  #
  #   class SyncJob
  #     include Sidekiq::Job
  #     include Sidekiq::Throttled::Job
  #
  #     sidekiq_throttle concurrency: {limit: 10}, threshold: {limit: 100, period: 3600}
  #   end
  #
  # A job over a concurrency limit (how many run at once) or a threshold (how
  # many start in a period) doesn't run: Robin reschedules it with a
  # backoff, as it does a job over one of its limiters, and it never counts
  # as failing. Limits, periods and key suffixes may be Procs, given the
  # job's arguments, and each limit shows on the dashboard's Limiters page.
  module Throttled
    # How many times a throttled job is rescheduled: sidekiq-throttled
    # never fails one.
    RESCHEDULES = 1_000_000

    # What a job over one of its limits raises (Robin reschedules it).
    OverLimit = Robin::Limiter::OverLimit

    # Sidekiq::Throttled.config: kept, and not needed (Robin's limiters
    # don't use a cooldown, and a throttled job is rescheduled).
    class Config
      attr_accessor :cooldown_period, :cooldown_threshold, :default_requeue_options

      def initialize
        @cooldown_period = 1.0
        @cooldown_threshold = 100
        @default_requeue_options = {with: :enqueue}
      end
    end

    class << self
      def config = @config ||= Config.new

      def configure = yield(config)

      # sidekiq-throttled 0.x's setup, which 1.x does as it loads.
      def setup!
      end
    end

    # What sidekiq_throttle registers: the limits a class's jobs run within.
    class Strategy
      # A job's limiter, which kind of limit it is, and whether it holds the
      # job back whatever the limiter says (a limit of 0 or less).
      Limit = Struct.new(:kind, :limiter, :held_back)

      def initialize(name, concurrency: nil, threshold: nil, key_suffix: nil, observer: nil, requeue: nil)
        @name = name
        @concurrency = [concurrency].flatten.compact.map { |spec| {key_suffix: key_suffix}.merge(spec) }
        @threshold = [threshold].flatten.compact.map { |spec| {key_suffix: key_suffix}.merge(spec) }
        @observer = observer
        return unless requeue&.key?(:to)

        Robin.logger.warn("#{name}: sidekiq-throttled's requeue to: isn't followed: a throttled job is rescheduled on its own queue")
      end

      # Runs the block (the job, with +args+) within its limits: its
      # concurrency limits, then its thresholds. Over one, it raises
      # OverLimit (after telling the observer), and Robin reschedules the
      # job.
      def within_limits(args, &)
        limits = limits(args)
        run(limits, &)
      rescue OverLimit => e
        over = limits.find { |limit| limit.limiter.equal?(e.limiter) }
        @observer&.call(over.kind, *args) if over
        raise
      end

      private

      def run(limits, &block)
        limit, *rest = limits
        return yield unless limit
        raise OverLimit, limit.limiter if limit.held_back

        limit.limiter.within_limit { run(rest, &block) }
      end

      def limits(args)
        concurrency = @concurrency.filter_map do |spec|
          limit(:concurrency, spec, args) { |name, count| Robin::Limiter.concurrent(name, count, wait_timeout: 0, lock_timeout: spec.fetch(:ttl, 900), reschedule: RESCHEDULES) }
        end
        threshold = @threshold.filter_map do |spec|
          period = call(spec.fetch(:period), args)
          limit(:threshold, spec, args) { |name, count| Robin::Limiter.window(name, count, period, wait_timeout: 0, reschedule: RESCHEDULES) }
        end
        concurrency + threshold
      end

      # The limit +spec+ sets for a job with +args+: none without a limit, and
      # one that holds the job back for a limit of 0 or less
      # (sidekiq-throttled's way of pausing a job).
      def limit(kind, spec, args)
        count = call(spec.fetch(:limit), args)
        return unless count

        suffix = spec.fetch(:key_suffix)
        name = suffix ? "throttled:#{@name}:#{kind}:#{call(suffix, args)}" : "throttled:#{@name}:#{kind}"
        Limit.new(kind, yield(name, [count, 1].max), !count.positive?)
      end

      def call(value, args) = value.respond_to?(:call) ? value.call(*args) : value
    end

    # Strategies by name: a class's (sidekiq_throttle), or one shared by
    # several (Registry.add, and sidekiq_throttle_as in each class).
    module Registry
      @strategies = {}

      class << self
        def add(name, **) = @strategies[name.to_s] = Strategy.new(name, **)

        def add_alias(new_name, old_name)
          strategy = @strategies[old_name.to_s] or raise "Strategy not found: #{old_name}"
          @strategies[new_name.to_s] = strategy
        end

        # The strategy for +name+, a class (or its name): its own, or its
        # closest superclass's.
        def get(name)
          strategy = @strategies[name.to_s] || inherited(name.to_s)
          (block_given? && strategy) ? yield(strategy) : strategy
        end

        def empty? = @strategies.empty?

        # Is a job of the class named +name+ throttled?
        # mutant:disable -- the empty? check only saves looking each job's
        # class up when nothing is throttled: the answer is the same.
        def throttled?(name) = !empty? && !get(name).nil?

        private

        def inherited(name)
          klass = constant(name)
          @strategies.values_at(*klass.ancestors.map(&:name)).compact.first if klass.is_a?(Module)
        end

        # mutant:disable -- `const_get` on Registry instead of Object finds
        # the same constants, as Registry has none of its own.
        def constant(name)
          Object.const_get(name)
        rescue NameError
          nil
        end
      end
    end

    # Gives a job class sidekiq_throttle.
    module Job
      def self.included(base) = base.extend(ClassMethods)

      module ClassMethods
        def sidekiq_throttle(**) = Registry.add(self, **)

        def sidekiq_throttle_as(name) = Registry.add_alias(self, name)
      end
    end

    # sidekiq-throttled's old name for Job.
    Worker = Job

    module Middlewares
      # Runs each throttled job within its limits (see Strategy).
      class Server
        include Robin::Middleware::Stateless

        def self.applies?(_job, payload, _queue) = Registry.throttled?(payload.fetch("wrapped") { payload.fetch("class") })

        # An Active Job job's class and arguments are its job's.
        def call(_job, payload, _queue, &)
          args = payload.fetch("args")
          if payload.key?("wrapped")
            job, = args
            args = job.fetch("arguments")
          end
          Registry.get(payload.fetch("wrapped") { payload.fetch("class") }).within_limits(args, &)
        end
      end
    end
  end

  configure_server do |config|
    config.server_middleware { |chain| chain.add(Throttled::Middlewares::Server) }
  end
end
