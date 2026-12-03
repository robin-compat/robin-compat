# frozen_string_literal: true

# (Apps require this on its own, before Sidekiq: GitLab's
# sidekiq-cluster does.)
require "robin"

module Sidekiq
  # The exceptions apps rescue or raise around retries.
  class JobRetry
    # Raised once a failure has been recorded for retry (by #local). A job
    # that raises it isn't retried: it's done, as on Sidekiq.
    class Handled < ::RuntimeError; end

    # Raise to stop a job without retrying it, as Robin::Discard does.
    class Skip < Handled; end

    # A job that raised Handled (or Skip) is done, as one that raised
    # Robin::Discard is: neither retried nor reported.
    module HandledFailure
      private

      def handle_failure(unit, payload, job_class, exception)
        exception.is_a?(Handled) ? complete(unit, payload) : super
      end
    end
    Robin::Processor.prepend(HandledFailure)

    # With "retry" true, a job retries at most config.max_retries times,
    # even with retry_for: it stops at whichever limit comes first. That's
    # Sidekiq 8.0's rule. Sidekiq 8.1, like Robin, lets retry_for alone set
    # the limit, which differs only when the window outlasts the retries.
    module CountLimit
      def max_retries(payload)
        (payload["retry"] == true) ? config.max_retries : super
      end
    end
    Robin::Retrier.prepend(CountLimit)

    # Sidekiq's default for a job's retries.
    DEFAULT_MAX_RETRY_ATTEMPTS = 25

    # What Robin's retrier acknowledges for a job #local handles: nothing,
    # as the job isn't in flight.
    NOTHING_IN_FLIGHT = Object.new
    def NOTHING_IN_FLIGHT.acknowledge(_tx) = nil

    # +capsule+ (a capsule or config, Sidekiq's or Robin's) says where
    # retries go.
    def initialize(capsule = nil)
      @config = if capsule.respond_to?(:robin)
        capsule.robin
      elsif capsule.respond_to?(:config)
        capsule.config
      else
        Robin.config
      end
    end

    # Runs the block (the job +jobinst+, or its class, from +jobstr+), and
    # if it fails, schedules its retry, or moves it to the dead set, as
    # Robin would, and raises Handled. A job that doesn't retry raises its
    # error.
    def local(jobinst, jobstr, queue)
      yield
    rescue Handled, Robin::Shutdown
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      job_class = jobinst.instance_of?(Class) ? jobinst : jobinst.class
      payload = Sidekiq.load_json(jobstr)
      payload["retry"] = job_class.get_sidekiq_options.fetch("retry") if payload["retry"].nil?
      raise unless payload.fetch("retry")

      # Sidekiq 7 stamps a failure with Time.now as a Float, to the
      # microsecond (Robin, to the millisecond), so two retries of a job
      # without a jid stay apart.
      payload["failed_at"] ||= Time.now.to_f if @config.job_timestamps.equal?(:seconds)
      # It retries on +queue+ (or its retry_queue, which Robin follows), as
      # on Sidekiq.
      payload["queue"] = queue

      Robin::Retrier.new(@config).handle(NOTHING_IN_FLIGHT, payload, job_class, e)
      raise Handled
    end
  end
end
