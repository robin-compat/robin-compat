# frozen_string_literal: true

require_relative "test_helper"
require "sidekiq/processor"

module ProcessorTestJobs
  RAN = Queue.new

  class Recorded
    include Sidekiq::Job

    def perform(what)
      raise ArgumentError, "boom" if what == "boom"

      sleep 0.5 if what == "slow"

      RAN << what
    end
  end
end

class SidekiqProcessorTest < RobinCompatTest
  include ProcessorTestJobs

  cover "Sidekiq::Processor*"

  def setup
    super
    RAN.clear
  end

  def capsule = Sidekiq.default_configuration.default_capsule

  # A job Sidekiq's fetch gave runs on the caller's thread, through
  # Robin's server path, as Coursemology's specs run their jobs: a
  # failure goes to the retries.
  def test_it_processes_a_job_sidekiqs_fetch_gave
    processor = Sidekiq::Processor.new(capsule)
    %w[ran boom].each do |what|
      Recorded.perform_async(what)
      raw = redis("RPOP", key("queue:default"))
      processor.send(:process, Sidekiq::BasicFetch::UnitOfWork.new("queue:default", raw, capsule))
    end

    assert_equal "ran", RAN.pop(timeout: 1)
    retried, = redis("ZRANGE", key("retry"), 0, -1)

    assert_equal [["boom"], "ArgumentError"], JSON.parse(retried).values_at("args", "error_class")
    assert_same capsule, processor.capsule
  end

  # A job Robin's fetch gave runs too, as it is.
  def test_it_processes_a_unit_robins_fetch_gave
    processor = Sidekiq::Processor.new(capsule)
    raw = JSON.generate({"class" => Recorded.name, "args" => ["robin"], "jid" => "r1", "queue" => "default"})
    fetcher = Robin::Fetcher.new(capsule, "me")
    in_flight = "#{fetcher.inflight_key}:#{Robin::Fetcher.mint}"
    redis("RPUSH", in_flight, raw)
    processor.send(:process, Robin::Fetcher::UnitOfWork.new("default", raw, fetcher, in_flight))

    assert_equal "robin", RAN.pop(timeout: 1)
  end

  # Started, it fetches and runs jobs on its own thread until it's
  # terminated, then calls its block with itself.
  def test_it_runs_jobs_on_its_own_thread
    stopped = Queue.new
    processor = Sidekiq::Processor.new(capsule) { |*args| stopped << args }

    assert_same processor, processor.start
    Recorded.perform_async("threaded")

    assert_equal "threaded", RAN.pop(timeout: 10)
    refute_same Thread.current, processor.thread
    processor.terminate(true)

    assert_equal [[processor]], [stopped.pop(timeout: 1)]
    refute_predicate processor.thread, :alive?
  end

  # It starts at once, from a fetch of its own (named for this process),
  # and terminate(true) waits for the running job, terminate alone not.
  def test_it_starts_at_once_and_terminate_waits_if_asked
    processor = Sidekiq::Processor.new(capsule)
    fetcher = processor.instance_variable_get(:@robin).instance_variable_get(:@fetcher)

    assert_match(/inflight:#{Regexp.escape(Robin.hostname)}:#{Process.pid}:\h{12}\z/o, fetcher.inflight_key)
    Recorded.perform_async("quick")
    processor.start

    assert_equal "quick", RAN.pop(timeout: 0.9)
    assert_equal "robin.default.0", processor.thread.name
    Recorded.perform_async("slow")
    sleep 0.01 until redis("LLEN", key("queue:default")).zero?
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    processor.terminate

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.3
    assert_predicate processor.thread, :alive?
    processor.terminate(true)

    assert_equal "slow", RAN.pop(timeout: 0)
    refute_predicate processor.thread, :alive?
  end

  def test_kill_stops_it_now
    processor = Sidekiq::Processor.new(capsule).start
    # (Once it's waiting for a job: killed sooner, its thread reports the
    # Shutdown it ends with.)
    sleep 0.01 until processor.thread.status == "sleep"
    processor.kill(true)

    refute_predicate processor.thread, :alive?
    assert_nil Sidekiq::Processor.new(capsule).terminate
    assert_nil Sidekiq::Processor.new(capsule).kill
    # (Never started, it has no thread to wait for.)
    assert_nil Sidekiq::Processor.new(capsule).terminate(true)
    assert_nil Sidekiq::Processor.new(capsule).kill(true)
  end

  # A thread killed before its loop began ends with Robin::Shutdown,
  # which waiting for it doesn't raise.
  def test_waiting_on_a_thread_killed_early
    ended = Thread.new do
      Thread.current.report_on_exception = false
      raise Robin::Shutdown
    end
    processor = Sidekiq::Processor.new(capsule)
    processor.instance_variable_set(:@robin, Struct.new(:thread) { def kill = nil }.new(ended))

    assert_nil processor.kill(true)
  end

  # What Robin's processor reports to: the block, as it stops or dies;
  # the rest is nothing to it.
  def test_its_callback
    calls = []
    callback = Sidekiq::Processor::Callback.new(:processor, ->(*args) { calls << args })
    error = ArgumentError.new("died")
    callback.processor_stopped(:robin)
    callback.processor_died(:robin, error)

    assert_equal [[:processor], [:processor, error]], calls
    assert_nil Sidekiq::Processor::Callback.new(:processor, nil).processor_stopped(:robin)
    assert_nil Sidekiq::Processor::Callback.new(:processor, nil).processor_died(:robin, error)
    assert_nil callback.work_started(1, 2)
    assert_nil callback.work_finished(1, 2, 3, 4)
    assert_nil callback.redis_failing(error)
    assert_nil callback.redis_recovered
  end

  # A job from Sidekiq's fetch, as Robin's processor sees it: not in
  # flight, and put back on its queue.
  def test_a_unit_of_sidekiqs_fetch
    work = Sidekiq::BasicFetch::UnitOfWork.new(key("queue:default"), "{}", capsule)
    unit = Sidekiq::Processor::Unit.new(work)

    assert_equal ["default", "{}", nil, nil], [unit.queue, unit.raw, unit.key, unit.acknowledge(:tx)]
    unit.requeue

    assert_equal ["{}"], redis("LRANGE", key("queue:default"), 0, -1)
  end
end
