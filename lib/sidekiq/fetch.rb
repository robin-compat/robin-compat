# frozen_string_literal: true

require "sidekiq"

module Sidekiq
  # Sidekiq's basic fetch, which apps subclass to change the queues each
  # fetch takes from. Robin's workers fetch with Robin's reliable fetch,
  # from the queues a fetch class set as config[:fetch_class] lists with
  # queues_cmd (see FetchFilter). Called directly, as apps' tests do,
  # retrieve_work pops a job as Sidekiq's does.
  class BasicFetch
    # Seconds retrieve_work waits for a job.
    TIMEOUT = 2

    # A job retrieve_work popped: +queue+ is its queue's key, +job+ its
    # JSON, +config+ the capsule.
    UnitOfWork = Struct.new(:queue, :job, :config) do
      def acknowledge = nil

      def queue_name = queue.delete_prefix("#{config.config.key("queue")}:")

      # Puts the job back, to be fetched next.
      def requeue = config.redis { |conn| conn.rpush(queue, job) }
    end

    attr_reader :config

    # +capsule+'s queues, by their keys, each as many times as its weight
    # (once, without weights: then they're checked in order).
    def initialize(capsule)
      @config = capsule
      @strictly_ordered_queues = capsule.strict?
      @queues = capsule.weights.flat_map { |name, weight| [capsule.config.key("queue", name)] * [weight, 1].max }
    end

    def redis(&) = config.redis(&)

    def logger = config.logger

    def retrieve_work
      queues = queues_cmd
      if queues.empty?
        sleep(TIMEOUT)
        return
      end

      queue, job = redis { |conn| conn.blocking_call(TIMEOUT, "brpop", *queues, TIMEOUT) }
      UnitOfWork.new(queue, job, config) if queue
    end

    # Puts the jobs of +units+ back on their queues.
    def bulk_requeue(units)
      return if units.empty?

      redis do |conn|
        conn.pipelined do |pipeline|
          units.group_by(&:queue).each { |queue, same| pipeline.rpush(queue, same.map(&:job)) }
        end
      end
      logger.info("Pushed #{units.size} jobs back to Redis")
    end

    # The keys of the queues to fetch from, in the order to check them:
    # strict order, or shuffled by weight.
    def queues_cmd = @strictly_ordered_queues ? @queues : @queues.shuffle.uniq
  end

  # Robin::Config#queue_filter for a config[:fetch_class]: each capsule
  # gets an instance of the class, built as Sidekiq builds its fetch, and
  # each fetch takes from the queues its queues_cmd lists.
  class FetchFilter
    # The filter for +klass+, or nil for one Robin needn't (Sidekiq's own
    # fetch) or can't follow (a fetch that isn't a BasicFetch, which
    # fetches in its own way), which it warns about on +config+'s logger.
    def self.for(klass, config)
      return if klass == BasicFetch

      unless klass.instance_of?(Class) && klass < BasicFetch
        config.logger.warn("config[:fetch_class] #{klass} isn't a Sidekiq::BasicFetch: Robin fetches jobs itself, so it's ignored")
        return
      end
      unless klass.instance_method(:retrieve_work).owner.equal?(BasicFetch)
        config.logger.warn("config[:fetch_class] #{klass}: Robin fetches jobs from the queues its queues_cmd lists, without calling its retrieve_work")
      end
      new(klass)
    end

    def initialize(klass)
      @klass = klass
      @fetches = {}
    end

    # (Workers racing to a capsule's first fetch may each build its fetch,
    # and one is kept.)
    def call(capsule, _queues)
      fetch = @fetches[capsule] ||= @klass.new(capsule)
      prefix = "#{capsule.config.key("queue")}:"
      fetch.queues_cmd.map { |key| key.delete_prefix(prefix) }
    end
  end
end
