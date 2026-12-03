# frozen_string_literal: true

require_relative "test_helper"

module JobRetryTestJobs
  class Retrying
    include Sidekiq::Job

    sidekiq_options queue: "r", retry: 3
  end

  # Retries after its own delay.
  class Later
    include Sidekiq::Job

    sidekiq_options queue: "r"
    sidekiq_retry_in { 10_000 }
  end

  # Raises what its argument names.
  class Raising
    include Sidekiq::Job

    RAISED = {"skip" => Sidekiq::JobRetry::Skip, "handled" => Sidekiq::JobRetry::Handled, "boom" => ArgumentError}.freeze

    def perform(what) = raise(RAISED.fetch(what))
  end

  # A manager that keeps nothing.
  class QuietManager
    def work_started(*) = nil

    def work_finished(*) = nil
  end

  class NotRetrying
    include Sidekiq::Job

    sidekiq_options retry: false
  end
end

class JobRetryTest < RobinCompatTest
  include JobRetryTestJobs

  cover "Sidekiq::JobRetry*"

  def job_json(klass, **fields) = Sidekiq.dump_json({"class" => klass.name, "queue" => "r", "args" => [1], "jid" => "j1"}.merge(fields.transform_keys(&:to_s)))

  def retries = redis("ZRANGE", key("retry"), 0, -1).map { |raw| Sidekiq.load_json(raw) }

  # As GitLab's specs put a failed job in the retry set: the failure is
  # recorded and Handled raised, with the job's error as its cause.
  def test_local_schedules_a_failed_jobs_retry
    error = assert_raises(Sidekiq::JobRetry::Handled) do
      Sidekiq::JobRetry.new(Sidekiq).local(Retrying.new, job_json(Retrying, retry: true), "r") { raise ArgumentError, "boom" }
    end

    assert_instance_of ArgumentError, error.cause
    job, = retries

    assert_equal 1, retries.size

    assert_equal ["j1", "ArgumentError", "boom", 0, "r"], job.values_at("jid", "error_class", "error_message", "retry_count", "queue")
    assert_equal :ran, Sidekiq::JobRetry.new.local(Retrying.new, job_json(Retrying), "r") { :ran }
  end

  # As on Sidekiq 7, a failure is stamped to the microsecond, so two
  # retries of a job without a jid stay apart; on 8, to the millisecond,
  # by Robin.
  def test_local_stamps_failures_as_its_sidekiq_does
    Sidekiq.compatible_with = "7.3"
    config.job_timestamps = :seconds
    message = Sidekiq.dump_json({"class" => Retrying.name, "args" => [1], "retry" => true})

    now = Time.at(1_700_000_000, 123_456, :usec)

    at_time(now) { assert_raises(Sidekiq::JobRetry::Handled) { Sidekiq::JobRetry.new.local(Retrying, message, "r") { raise "boom" } } }

    assert_equal [now.to_f], retries.map { |job| job.fetch("failed_at") }
    redis("DEL", key("retry"))
    config.job_timestamps = :milliseconds
    assert_raises(Sidekiq::JobRetry::Handled) { Sidekiq::JobRetry.new.local(Retrying, message, "r") { raise "boom" } }

    assert_instance_of Integer, retries.first.fetch("failed_at")
  end

  # It retries on the queue it's given (a job hash may have none, as
  # GitLab's specs make them), or on its retry_queue.
  def test_local_retries_on_its_queue
    message = Sidekiq.dump_json({"class" => Retrying.name, "args" => [1], "retry" => true})
    assert_raises(Sidekiq::JobRetry::Handled) { Sidekiq::JobRetry.new.local(Retrying, message, "given") { raise "boom" } }
    assert_raises(Sidekiq::JobRetry::Handled) { Sidekiq::JobRetry.new.local(Retrying, job_json(Retrying, retry_queue: "later", jid: "j2"), "given") { raise "boom" } }

    assert_equal %w[given later], retries.map { |job| job.fetch("queue") }.sort
  end

  # Without "retry" in the job, its class's option decides.
  def test_local_takes_the_classs_retry_option
    assert_raises(Sidekiq::JobRetry::Handled) { Sidekiq::JobRetry.new.local(Retrying.new, job_json(Retrying), "r") { raise "boom" } }
    error = assert_raises(RuntimeError) { Sidekiq::JobRetry.new.local(NotRetrying.new, job_json(NotRetrying), "r") { raise "lost" } }

    assert_equal "lost", error.message
    assert_raises(RuntimeError) { Sidekiq::JobRetry.new.local(Retrying.new, job_json(Retrying, retry: false), "r") { raise "lost" } }
    assert_equal 1, retries.size
  end

  # The job's class says how long its retry waits, read as the job
  # fails, so a stub of its block counts (as GitLab's specs stub it), and
  # the class may stand for the job (as GitLab's specs pass it).
  def test_local_retries_after_the_classs_delay
    assert_raises(Sidekiq::JobRetry::Handled) { Sidekiq::JobRetry.new.local(Later.new, job_json(Later), "r") { raise "boom" } }
    Later.singleton_class.alias_method(:real_block, :sidekiq_retry_in_block)
    Later.define_singleton_method(:sidekiq_retry_in_block) { proc { 50_000 } }
    assert_raises(Sidekiq::JobRetry::Handled) { Sidekiq::JobRetry.new.local(Later, job_json(Later, jid: "j2"), "r") { raise "boom" } }
    scores = redis("ZRANGE", key("retry"), 0, -1, "WITHSCORES").each_slice(2).map { |_, at| Float(at) }

    assert_in_delta Time.now.to_f + 10_000, scores.first, 1_000
    assert_in_delta Time.now.to_f + 50_000, scores.last, 1_000
    assert_raises(RuntimeError) { Sidekiq::JobRetry.new.local(NotRetrying, job_json(NotRetrying), "r") { raise "lost" } }
  ensure
    Later.singleton_class.alias_method(:sidekiq_retry_in_block, :real_block)
    Later.singleton_class.remove_method(:real_block)
  end

  def test_local_lets_handled_and_shutdown_through
    [Sidekiq::JobRetry::Handled, Sidekiq::Shutdown].each do |klass|
      assert_raises(klass) { Sidekiq::JobRetry.new.local(Retrying.new, job_json(Retrying, retry: true), "r") { raise klass } }
    end
    assert_empty retries
  end

  # Its retries go to the config it's given: a Sidekiq or Robin capsule
  # or config, or Robin's.
  def test_where_retries_go
    other = Robin::Config.new

    assert_same config, Sidekiq::JobRetry.new.instance_variable_get(:@config)
    assert_same config, Sidekiq::JobRetry.new(Sidekiq).instance_variable_get(:@config)
    assert_same other, Sidekiq::JobRetry.new(Sidekiq::Config.new(other)).instance_variable_get(:@config)
    assert_same other, Sidekiq::JobRetry.new(other.capsule("default")).instance_variable_get(:@config)
    assert_equal 25, Sidekiq::JobRetry::DEFAULT_MAX_RETRY_ATTEMPTS
    assert_nil Sidekiq::JobRetry::NOTHING_IN_FLIGHT.acknowledge(:tx)
  end

  # A job that raises Skip or Handled is done, as on Sidekiq: neither
  # retried, nor dead, nor reported. Another error is retried.
  def test_a_job_that_raises_handled_or_skip_is_done
    reported = []
    config.error_handlers << ->(error, _context, *) { reported << error.class }
    fetcher = Robin::Fetcher.new(config.default_capsule, "me")
    processor = Robin::Processor.new(QuietManager.new, config.default_capsule, fetcher, 0)
    acked = []
    units = %w[skip handled boom].map do |what|
      raw = Sidekiq.dump_json({"class" => Raising.name, "args" => [what], "jid" => "j-#{what}", "queue" => "default", "retry" => true})
      key = "#{fetcher.inflight_key}:#{Robin::Fetcher.mint}"
      redis("RPUSH", key, raw)
      unit = Robin::Fetcher::UnitOfWork.new("default", raw, fetcher, key)
      processor.send(:process, unit)
      acked << processor.instance_variable_get(:@unacked)
      unit
    end

    assert_equal ["j-boom"], retries.map { |job| job.fetch("jid") }
    assert_equal units.first(2).map(&:key), acked.first(2), "a job that raised Handled or Skip is acknowledged as done"
    assert_equal 0, redis("ZCARD", key("dead"))
    assert_equal [ArgumentError], reported
  end
end
