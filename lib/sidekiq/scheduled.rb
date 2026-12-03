# frozen_string_literal: true

require "sidekiq"

module Sidekiq
  # Sidekiq's scheduled-job enqueuer and poller. Robin's server moves due
  # jobs onto their queues itself, so these are for apps that call them
  # (tests that promote due retries, say) or build on them (a subclass of
  # Enq, a module prepended to Poller).
  module Scheduled
    SETS = %w[retry schedule].freeze

    # Moves due jobs from sorted sets onto their queues, as Sidekiq's
    # does: each pushed again through its client (+@client+, which a
    # subclass may replace, as GitLab's routes jobs to their Redis shard).
    class Enq
      # Takes the earliest job of a sorted set that's due.
      ZPOPBYSCORE = <<~LUA
        local jobs = redis.call("ZRANGE", KEYS[1], "-inf", ARGV[1], "BYSCORE", "LIMIT", 0, 1)
        if jobs[1] then
          redis.call("ZREM", KEYS[1], jobs[1])
          return jobs[1]
        end
        return false
      LUA

      def initialize(container)
        @config = container
        @client = Sidekiq::Client.new(config: container)
        @done = false
      end

      # Pushes the jobs of +sorted_sets+ ("retry", "schedule") that are due
      # by Time.now (which apps' tests set), one at a time, until there are
      # none or it's terminated.
      def enqueue_jobs(sorted_sets = SETS)
        robin = @config.robin
        now = Time.now.to_f.to_s
        sorted_sets.each do |set|
          while !@done && (job = robin.redis { |c| c.call("EVAL", ZPOPBYSCORE, 1, robin.key(set), now) })
            @client.push(Sidekiq.load_json(job))
          end
        end
      end

      def terminate
        @done = true
      end
    end

    # Sidekiq's poller, which an app may prepend to. It enqueues due jobs
    # with config[:scheduled_enq] (Enq, or a subclass) when asked to, as
    # Robin's own scheduler runs in Robin's server.
    class Poller
      def initialize(config = Sidekiq.default_configuration)
        @config = config
        @enq = (config[:scheduled_enq] || Enq).new(config)
      end

      def enqueue = @enq.enqueue_jobs

      def start
      end

      def terminate = @enq.terminate
    end
  end
end
