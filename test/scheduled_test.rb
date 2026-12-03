# frozen_string_literal: true

require_relative "test_helper"
require "sidekiq/scheduled"

module ScheduledTestJobs
  class Later
    include Sidekiq::Job

    def perform(*) = nil
  end
end

class ScheduledTest < RobinCompatTest
  cover "Sidekiq::Scheduled*"

  def enq = Sidekiq::Scheduled::Enq.new(Sidekiq.default_configuration)

  def retry_job(jid, at)
    redis("ZADD", key("retry"), at.to_f, Sidekiq.dump_json({"class" => "ScheduledTestJobs::Later", "queue" => "default", "args" => [], "jid" => jid}))
  end

  def queued = redis("LRANGE", key("queue:default"), 0, -1).map { |json| Sidekiq.load_json(json).fetch("jid") }

  def test_enqueue_jobs_moves_jobs_due_by_time_now
    jid = ScheduledTestJobs::Later.perform_in(3600)
    retry_job("r", Time.now + 3600)

    assert_equal 0, enq.enqueue_jobs
    travel(7200) do
      assert_equal 2, enq.enqueue_jobs
    end

    assert_equal [jid, "r"].sort, queued.sort
    assert_equal 0, redis("ZCARD", key("schedule")) + redis("ZCARD", key("retry"))
  end

  def test_enqueue_jobs_moves_only_the_sets_given
    ScheduledTestJobs::Later.perform_in(60)
    retry_job("r", Time.now + 60)

    travel(120) do
      assert_equal 1, enq.enqueue_jobs(["retry"])
    end

    assert_equal ["r"], queued
    assert_equal 1, redis("ZCARD", key("schedule"))
  end

  def test_enqueue_jobs_moves_more_than_a_batch
    3.times { |i| retry_job("r#{i}", Time.now - 1) }

    with_batch(2) do
      assert_equal 3, enq.enqueue_jobs(["retry"])
    end

    assert_equal %w[r0 r1 r2], queued.sort
  end

  def test_terminate
    assert_nil enq.terminate
  end

  def test_poller_enqueues_with_its_enq
    retry_job("r", Time.now - 1)
    poller = Sidekiq::Scheduled::Poller.new

    assert_nil poller.start
    assert_equal 1, poller.enqueue
    assert_nil poller.terminate
    assert_equal ["r"], queued
  end

  def test_poller_takes_the_scheduled_enq_option
    calls = []
    custom = Class.new(Sidekiq::Scheduled::Enq) do
      define_method(:initialize) { |container| (calls << container) && super(container) }
      define_method(:enqueue_jobs) { |*| :custom }
    end
    sidekiq = Sidekiq.default_configuration
    sidekiq[:scheduled_enq] = custom
    poller = Sidekiq::Scheduled::Poller.new(sidekiq)

    assert_equal :custom, poller.enqueue
    assert_equal [sidekiq], calls
  end

  def test_the_sets
    assert_equal %w[retry schedule], Sidekiq::Scheduled::SETS
    assert_equal Robin::Scheduler::BATCH, Sidekiq::Scheduled::Enq::BATCH
  end

  private

  def with_batch(size)
    old = Sidekiq::Scheduled::Enq::BATCH
    Sidekiq::Scheduled::Enq.send(:remove_const, :BATCH)
    Sidekiq::Scheduled::Enq.const_set(:BATCH, size)
    yield
  ensure
    Sidekiq::Scheduled::Enq.send(:remove_const, :BATCH)
    Sidekiq::Scheduled::Enq.const_set(:BATCH, old)
  end
end
