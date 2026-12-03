# frozen_string_literal: true

require "sidekiq"

module Sidekiq
  # Sidekiq's scheduled-job enqueuer and poller. Robin's server moves due
  # jobs onto their queues itself, so these are for apps that call them
  # (tests that promote due retries, say) or build on them (a subclass of
  # Enq, a module prepended to Poller).
  module Scheduled
    SETS = %w[retry schedule].freeze

    # Moves due jobs from sorted sets onto their queues.
    class Enq
      # How many jobs one round trip moves.
      BATCH = Robin::Scheduler::BATCH

      def initialize(container)
        @config = container
      end

      # Moves the jobs of +sorted_sets+ ("retry", "schedule") that are due
      # by Time.now (which apps' tests set) onto their queues, as Robin's
      # scheduler does, and returns how many it moved. (Robin moves them
      # in Redis: they don't go through a client, Sidekiq's or a
      # subclass's own.)
      def enqueue_jobs(sorted_sets = SETS)
        robin = @config.robin
        now = (Time.now.to_f * 1000).to_i
        sorted_sets.sum do |set|
          moved = 0
          robin.redis do |conn|
            loop do
              count, = conn.evalsha(Robin::Scripts::ENQUEUE_DUE, [robin.key(set), robin.key("queues")],
                [Robin.epoch_seconds(now), "#{robin.key("queue")}:", BATCH, robin.job_timestamp(now)])
              moved += count
              break if count < BATCH
            end
          end
          moved
        end
      end

      def terminate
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
