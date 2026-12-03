# frozen_string_literal: true

require_relative "test_helper"
require "sidekiq/job_logger"

class JobLoggerTest < RobinCompatTest
  cover "Sidekiq::JobLogger*"
  cover "Sidekiq::Config#warn_job_logger"
  cover "Sidekiq::Config#[]="

  def setup
    super
    @log = StringIO.new
    config.logger = Logger.new(@log)
    config.logger.formatter = ->(severity, _time, _progname, message) { "#{severity} #{message} #{Sidekiq::Context.current.except(:elapsed)}|" }
  end

  def sidekiq = Sidekiq.default_configuration

  def job_logger = Sidekiq::JobLogger.new(sidekiq)

  def test_it_logs_a_jobs_start_and_end_with_how_long_it_took
    elapsed = []
    Sidekiq::Context.with(jid: "j") do
      ran = []
      job_logger.call({}, "q") { ran << :ran }

      assert_equal [:ran], ran
      elapsed << Sidekiq::Context.current.fetch(:elapsed)
      assert_raises(ArgumentError) { job_logger.call({}, "q") { raise ArgumentError } }
      elapsed << Sidekiq::Context.current.fetch(:elapsed)
    end

    assert_equal 'INFO start {jid: "j"}|INFO done {jid: "j"}|INFO start {jid: "j"}|INFO fail {jid: "j"}|', @log.string.gsub("=>", ": ").gsub(/:(\w+): /, '\1: ')
    assert(elapsed.all? { |seconds| seconds.is_a?(Float) && seconds >= 0 && seconds < 5 })
  end

  def test_it_takes_the_elapsed_time_in_milliseconds_rounded
    Sidekiq::Context.with({}) do
      job_logger.call({}, "q") { sleep 0.0123 }

      assert_in_delta 0.012, Sidekiq::Context.current.fetch(:elapsed), 0.01
      assert_equal Sidekiq::Context.current.fetch(:elapsed).round(3), Sidekiq::Context.current.fetch(:elapsed)
    end
  end

  def test_skip_default_job_logging
    sidekiq[:skip_default_job_logging] = true

    ran = []
    Sidekiq::Context.with({}) do
      job_logger.call({}, "q") { ran << :ran }
      assert_raises(ArgumentError) { job_logger.call({}, "q") { raise ArgumentError } }
    end

    assert_equal [:ran], ran
    assert_empty @log.string
  end

  def test_prepare_sets_the_jobs_logging_context
    seen = []
    job = {"jid" => "j1", "class" => "Wrapper", "wrapped" => "MyJob", "bid" => "b", "tags" => ["t"], "other" => 1}
    job_logger.prepare(job) { seen << Sidekiq::Context.current.dup }
    job_logger.prepare(job.except("wrapped", "bid")) { seen << Sidekiq::Context.current.dup }
    sidekiq[:logged_job_attributes] = ["other"]
    job_logger.prepare(job) { seen << Sidekiq::Context.current.dup }

    assert_equal [{jid: "j1", class: "MyJob", bid: "b", tags: ["t"]}, {jid: "j1", class: "Wrapper", tags: ["t"]}, {jid: "j1", class: "MyJob", other: 1}], seen
    assert_empty Sidekiq::Context.current
  end

  def test_prepare_logs_at_the_jobs_log_level
    levels = []
    config.logger.level = :info
    job_logger.prepare({"jid" => "j", "log_level" => "debug"}) { levels << config.logger.level }
    job_logger.prepare({"jid" => "j"}) { levels << config.logger.level }

    assert_equal [Logger::DEBUG, Logger::INFO], levels
    assert_equal :done, job_logger.prepare({"jid" => "j", "log_level" => "warn"}) { :done }
  end

  def test_a_job_logger_of_the_apps_own_is_warned_about
    custom = Class.new(Sidekiq::JobLogger) do
      def self.name = "MyLogger"
      def self.to_s = name
    end
    sidekiq[:job_logger] = custom
    sidekiq[:job_logger] = Sidekiq::JobLogger
    sidekiq[:job_logger] = nil

    assert_equal "WARN config[:job_logger] = MyLogger isn't used: Robin logs each job itself {}|", @log.string
    assert_nil sidekiq[:job_logger]
  end
end
