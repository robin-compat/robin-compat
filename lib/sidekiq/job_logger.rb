# frozen_string_literal: true

require "sidekiq"

module Sidekiq
  # Sidekiq's job logger, for apps that subclass it or call it (GitLab's
  # structured logger does both). Robin's server logs each job itself, so
  # config[:job_logger] isn't used there (setting it is logged).
  class JobLogger
    # The job fields that go into the logging context, without
    # config[:logged_job_attributes].
    LOGGED_JOB_ATTRIBUTES = %w[bid tags].freeze

    def initialize(config)
      @config = config
      @logger = @config.logger
      @skip = !!@config[:skip_default_job_logging]
    end

    # Logs the job's start and its end ("done" or "fail"), with how long it
    # took in the context.
    def call(_item, _queue)
      start = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
      @logger.info { "start" } unless @skip

      yield

      Sidekiq::Context.add(:elapsed, elapsed(start))
      @logger.info { "done" } unless @skip
    rescue Exception # rubocop:disable Lint/RescueException
      Sidekiq::Context.add(:elapsed, elapsed(start))
      @logger.info { "fail" } unless @skip
      raise
    end

    # Runs the block with the job's logging context (its jid, its class,
    # or the wrapped Active Job class, and the logged job attributes), at
    # the job's log_level if it has one.
    def prepare(job_hash, &)
      context = {jid: job_hash["jid"], class: job_hash["wrapped"] || job_hash["class"]}
      (@config[:logged_job_attributes] || LOGGED_JOB_ATTRIBUTES).each do |attr|
        context[attr.to_sym] = job_hash[attr] if job_hash.key?(attr)
      end
      Sidekiq::Context.with(context) do
        level = job_hash["log_level"]
        level ? @logger.with_level(level, &) : yield
      end
    end

    private

    def elapsed(start) = (::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start).round(3)
  end
end
