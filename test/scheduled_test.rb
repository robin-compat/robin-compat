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

  def test_enqueue_jobs_pushes_jobs_due_by_time_now
    jid = ScheduledTestJobs::Later.perform_in(3600)
    retry_job("r", Time.now + 3600)
    enq.enqueue_jobs

    assert_empty queued
    travel(7200) { enq.enqueue_jobs }

    assert_equal ["r", jid], queued.reverse
    assert_equal 0, redis("ZCARD", key("schedule")) + redis("ZCARD", key("retry"))
  end

  def test_enqueue_jobs_pushes_only_the_sets_given
    ScheduledTestJobs::Later.perform_in(60)
    retry_job("r", Time.now + 60)

    assert_equal ["retry"], travel(120) { enq.enqueue_jobs(["retry"]) }
    assert_equal ["r"], queued
    assert_equal 1, redis("ZCARD", key("schedule"))
  end

  # Each job goes through the client, which a subclass may replace, as
  # GitLab's routes each job to its Redis shard.
  def test_jobs_go_through_its_client
    3.times { |i| retry_job("r#{i}", Time.now - 1) }
    pushed = []
    client = Object.new
    client.define_singleton_method(:push) { |job| pushed << job.fetch("jid") }
    custom = Class.new(Sidekiq::Scheduled::Enq) do
      define_method(:initialize) do |container|
        super(container)
        @client = client
      end
    end
    custom.new(Sidekiq.default_configuration).enqueue_jobs

    assert_equal %w[r0 r1 r2], pushed.sort
    assert_empty queued
  end

  def test_terminate_stops_it
    2.times { |i| retry_job("r#{i}", Time.now - 1) }
    stopping = enq
    client = Sidekiq::Client.new
    client.define_singleton_method(:push) do |job|
      stopping.terminate
      super(job)
    end
    stopping.instance_variable_set(:@client, client)
    stopping.enqueue_jobs

    assert_equal 1, queued.size
    assert_equal 1, redis("ZCARD", key("retry"))
  end

  def test_poller_enqueues_with_its_enq
    retry_job("r", Time.now - 1)
    poller = Sidekiq::Scheduled::Poller.new

    assert_nil poller.start
    poller.enqueue

    assert_equal ["r"], queued
    assert_true poller.terminate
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
  end
end
