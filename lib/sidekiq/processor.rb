# frozen_string_literal: true

require "securerandom"
require "sidekiq"
require "sidekiq/fetch"

module Sidekiq
  # Sidekiq's processor, on Robin's: it runs jobs through Robin's server
  # path (server middleware, retries, the dead set), on its own thread
  # (#start) or, given one job, on the caller's (#process). Robin's server
  # makes its own; this is for apps' tests that drive one, as
  # Coursemology's run their jobs in-process.
  #
  #   processor = Sidekiq::Processor.new(Sidekiq.default_configuration.default_capsule) { |_processor, _error| }
  #   processor.start
  #   processor.terminate(true)
  class Processor
    # What Robin's processor reports to as it works: here, the block
    # Sidekiq's processor takes, called as it stops (with the error, if it
    # died).
    class Callback
      def initialize(processor, block)
        @processor = processor
        @block = block
      end

      def processor_stopped(_robin) = @block&.call(@processor)

      def processor_died(_robin, error) = @block&.call(@processor, error)

      def work_started(*)
      end

      def work_finished(*)
      end

      def redis_failing(*)
      end

      def redis_recovered
      end
    end

    # A job Sidekiq's fetch gave (BasicFetch::UnitOfWork), as Robin's
    # processor runs one: not in flight, so there's nothing to
    # acknowledge, and putting it back pushes it on its queue again.
    Unit = Struct.new(:work) do
      def queue = work.queue_name

      def raw = work.job

      def key = nil

      def acknowledge(_conn = nil) = nil

      def requeue = work.requeue
    end

    attr_reader :capsule

    def initialize(capsule, &block)
      @capsule = capsule
      fetcher = Robin::Fetcher.new(capsule, "#{Robin.hostname}:#{::Process.pid}:#{SecureRandom.hex(6)}")
      @robin = Robin::Processor.new(Callback.new(self, block), capsule, fetcher, 0)
    end

    # Fetches and runs jobs on a thread of its own until terminated.
    # mutant:disable -- a negative delay starts it at once, as 0 does.
    def start
      @robin.start(0)
      self
    end

    # Stops after the running job; with +wait+, once it has.
    def terminate(wait = false)
      @robin.terminate
      thread&.join if wait
    end

    # Stops now, interrupting the running job; with +wait+, once it has.
    # (A thread killed before its loop began ends with Robin::Shutdown.)
    # mutant:disable -- whether it waited can't be told apart reliably: an
    # interrupted thread may end before kill returns either way.
    def kill(wait = false)
      @robin.kill
      return unless wait

      begin
        thread&.join
      rescue Robin::Shutdown
        nil
      end
    end

    def thread = @robin.thread

    private

    # Runs +work+ (a BasicFetch::UnitOfWork, or a unit Robin's fetch gave)
    # on this thread.
    # mutant:disable -- send and __send__ call the same method here, and
    # nothing subclasses BasicFetch::UnitOfWork, so is_a? and instance_of?
    # agree.
    def process(work)
      @robin.send(:process, work.is_a?(BasicFetch::UnitOfWork) ? Unit.new(work) : work)
    end
  end
end
