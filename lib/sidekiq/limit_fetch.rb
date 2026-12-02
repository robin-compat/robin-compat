# frozen_string_literal: true

require "sidekiq"
require "sidekiq/api"

module Sidekiq
  # sidekiq-limit_fetch's interface, on Robin's limiters:
  #
  #   Sidekiq::Queue["imports"].limit = 2         # at most 2 at once, in all
  #   Sidekiq::Queue["imports"].process_limit = 1 # and 1 in each process
  #
  # or, in config/sidekiq.yml, set as a server starts:
  #
  #   :limits:
  #     imports: 2
  #   :process_limits:
  #     imports: 1
  #
  # A worker leaves a queue at its limit out of the queues it fetches from
  # (Global::Selector.acquire picks them, as the gem's does), and a job
  # fetched over a limit all the same (another process took the last slot)
  # is rescheduled with a backoff, as with Robin's own limiters, never
  # counting as failing. A limit of 0 holds the queue's jobs back. Limits
  # are kept where the gem keeps them in Redis, so they carry over.
  # Blocking queues (:blocking, Queue#block) aren't followed, which is
  # logged.
  module LimitFetch
    # Where the gem keeps a queue's settings: "limit_fetch:limit:imports".
    PREFIX = "limit_fetch"

    # How many times a job over a limit is rescheduled: the gem never
    # fails one.
    RESCHEDULES = 1_000_000

    # How long a job holds its slot of a queue's limit at most: a process
    # that dies leaves its slots taken until then.
    LOCK_TIMEOUT = 900

    # What a job over a limit raises (Robin reschedules it).
    OverLimit = Robin::Limiter::OverLimit

    @running = Hash.new(0)
    @lock = Mutex.new
    @queues = {}

    class << self
      # Sidekiq::Queue[name]: the same Queue each time, as with the gem, so
      # a limit this process set outlasts the server's start (see start).
      # (Threads racing to a queue's first use may each make one, and one
      # is kept.)
      def queue(name) = @queues[name.to_s] ||= Queue.new(name)

      # Under the app's key prefix (none, unless it has a namespace), as
      # the gem's are under its namespace.
      def key(setting, queue) = "#{Robin.config.key_prefix}#{PREFIX}:#{setting}:#{queue}"

      # Each queue's [limit, process limit, paused for a while], by name, in
      # one round trip.
      def settings(queues)
        keys = queues.flat_map { |queue| [key("limit", queue), key("process_limit", queue), key("pause", queue)] }
        return {} if keys.empty?

        replies = RedisConnection.with { |c| c.call("MGET", keys) }.each_slice(3).map do |limit, process_limit, pause|
          [limit&.to_i, process_limit&.to_i, !pause.nil?]
        end
        queues.zip(replies).to_h
      end

      def setting(queue) = settings([queue]).fetch(queue)

      # The limiter holding a queue's +limit+ across processes.
      def limiter(queue, limit)
        Robin::Limiter::Concurrent.new("limit_fetch:#{queue}", [limit, 1].max, wait_timeout: 0, lock_timeout: LOCK_TIMEOUT, reschedule: RESCHEDULES)
      end

      # How many of a queue's jobs this process runs.
      def running(queue) = @running[queue]

      # Whether a fetch may take from +queue+.
      def available?(queue, limit, process_limit, paused)
        return false if paused
        return false if process_limit && running(queue) >= process_limit

        limit.nil? || limiter(queue, limit).used < limit
      end

      # Runs the block (a job from +queue+) within the queue's limits.
      def within_limits(queue, &)
        limit, process_limit = setting(queue)
        within_process_limit(queue, process_limit) { within_limit(queue, limit, &) }
      end

      # Applies the server's :limits and :process_limits to its queues, as
      # the gem does as a server starts: a queue without one has none
      # (unless this process set its limit already).
      def start(config)
        limits = config[:limits].to_h.transform_keys(&:to_s)
        process_limits = config[:process_limits].to_h.transform_keys(&:to_s)
        config.queues.each do |name|
          limited = queue(name)
          limited.limit = limits[name] unless limited.limit_changed?
          limited.process_limit = process_limits[name]
        end
        config.logger.warn("sidekiq-limit_fetch's :blocking queues aren't followed") if config[:blocking]
      end

      # Puts the selector in front of the fetch's queue filter.
      def filter(previous)
        lambda do |capsule, queues|
          queues = previous.call(capsule, queues) if previous
          Global::Selector.acquire(queues, "")
        end
      end

      private

      def within_limit(queue, limit, &)
        return yield unless limit

        limiter = limiter(queue, limit)
        raise OverLimit, limiter unless limit.positive?

        limiter.within_limit(&)
      end

      def within_process_limit(queue, limit)
        return yield unless limit

        @lock.synchronize do
          raise OverLimit, Robin::Limiter::Concurrent.new("limit_fetch:#{queue}:process", [limit, 1].max, reschedule: RESCHEDULES) unless running(queue) < limit

          @running[queue] += 1
        end
        begin
          yield
        ensure
          @lock.synchronize { @running[queue] -= 1 }
        end
      end
    end

    module Global
      # Picks the queues a fetch takes from: those neither paused for a
      # while nor at a limit. Apps prepend to it (Dawarich's skips the
      # check while its queues are empty).
      #
      # As the gem's, its methods are instance methods too (extend self),
      # so a class may include it (Dawarich's tests do).
      module Selector
        extend self

        def acquire(queues, _namespace)
          settings = LimitFetch.settings(queues)
          queues.select { |queue| LimitFetch.available?(queue, *settings.fetch(queue)) }
        end

        # The gem's release of what acquire reserved: nothing is.
        def release(_queues, _namespace)
        end
      end
    end

    # Runs each job within its queue's limits.
    class Middleware
      include Robin::Middleware::Stateless

      def call(_job, _payload, queue, &) = LimitFetch.within_limits(queue, &)
    end

    # The gem's settings on Sidekiq::Queue.
    module QueueLimits
      def limit = LimitFetch.setting(name).fetch(0)

      def limit=(value)
        @limit_changed = true
        set("limit", value)
      end

      def limit_changed? = @limit_changed == true

      def process_limit = LimitFetch.setting(name).fetch(1)

      def process_limit=(value)
        set("process_limit", value)
      end

      # Stops fetches taking from the queue for +milliseconds+.
      def pause_for_ms(milliseconds) = RedisConnection.with { |c| c.call("SET", LimitFetch.key("pause", name), "1", "PX", milliseconds) }

      def pause = pause!

      def unpause
        RedisConnection.with { |c| c.call("DEL", LimitFetch.key("pause", name)) }
        unpause!
      end

      def paused? = super || LimitFetch.setting(name).fetch(2)

      # How many of its jobs run, in every process.
      def busy = WorkSet.new.count { |_process, _thread, work| work.queue == name }

      # How many of its jobs this process runs.
      def local_busy? = LimitFetch.running(name).positive?

      def block = blocking("block")

      def block_except(*queues)
        raise ArgumentError if queues.empty?

        blocking("block_except")
      end

      def unblock
      end

      def blocking? = false

      def clear_limits
        self.limit = nil
        self.process_limit = nil
        RedisConnection.with { |c| c.call("DEL", LimitFetch.key("pause", name)) }
      end

      def explain = "Limit: #{limit.inspect}\nProcess limit: #{process_limit.inspect}\nBusy: #{busy}\nPaused: #{paused?}\n"

      private

      def set(setting, value)
        RedisConnection.with { |c| value ? c.call("SET", LimitFetch.key(setting, name), value) : c.call("DEL", LimitFetch.key(setting, name)) }
      end

      def blocking(method)
        Robin.logger.warn("Sidekiq::Queue##{method} (sidekiq-limit_fetch) isn't followed: robin-compat doesn't block queues")
        nil
      end
    end

    Queue.include(QueueLimits)
  end

  configure_server do |config|
    config.server_middleware { |chain| chain.add(LimitFetch::Middleware) }
    config.on(:startup) do
      LimitFetch.start(config)
      config.queue_filter = LimitFetch.filter(config.queue_filter)
    end
  end
end
