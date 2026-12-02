# frozen_string_literal: true

require_relative "test_helper"
require "sidekiq/fetch"

module FetchTestClasses
  # Leaves the "held" queue out, as Sure's fetch leaves its low-priority
  # AI queue out while a chat needs the AI thread.
  class Holding < Sidekiq::BasicFetch
    def queues_cmd = super - [config.config.key("queue", "held")]
  end

  # Also puts back a job it shouldn't have taken, which Robin can't follow.
  class Rechecking < Holding
    def retrieve_work = super
  end

  class Empty < Sidekiq::BasicFetch
    def queues_cmd = []
  end
end

class FetchTest < RobinCompatTest
  cover "Sidekiq::BasicFetch*"
  cover "Sidekiq::FetchFilter*"
  cover "Sidekiq::Config#fetch_class="
  cover "Sidekiq::Config#[]="

  def setup
    super
    @log = StringIO.new
    config.logger = Logger.new(@log)
    config.default_capsule.queues = %w[a held]
  end

  def capsule = config.default_capsule

  def push(queue, *jobs) = redis("LPUSH", key("queue:#{queue}"), *jobs)

  def test_queues_cmd_is_the_capsules_queue_keys_in_order_or_by_weight
    capsule.queues = %w[a b c d e]
    strict = Sidekiq::BasicFetch.new(capsule)

    assert_equal [%w[a b c d e].map { |queue| key("queue:#{queue}") }] * 20, Array.new(20) { strict.queues_cmd }
    capsule.queues = ["a,9", "b,1", "c"]

    assert_equal({key("queue:a") => 9, key("queue:b") => 1, key("queue:c") => 1}, Sidekiq::BasicFetch.new(capsule).instance_variable_get(:@queues).tally)
    capsule.queues = ["a,9", "b,1"]
    fetch = Sidekiq::BasicFetch.new(capsule)
    orders = Array.new(300) { fetch.queues_cmd }

    assert(orders.all? { |order| order.sort == [key("queue:a"), key("queue:b")] })
    assert_operator orders.count { |order| order.first == key("queue:a") }, :>, 200
    assert_operator orders.count { |order| order.first == key("queue:b") }, :>, 5
  end

  def test_retrieve_work_pops_a_job_as_sidekiq_does
    push("a", "first", "second")
    fetch = Sidekiq::BasicFetch.new(capsule)
    work = fetch.retrieve_work

    assert_equal [key("queue:a"), "first", capsule, "a"], [work.queue, work.job, work.config, work.queue_name]
    assert_nil work.acknowledge
    work.requeue

    assert_equal %w[second first], redis("LRANGE", key("queue:a"), 0, -1)
    assert_equal "first", fetch.retrieve_work.job
    assert_same capsule, fetch.config
    assert_same config.logger, fetch.logger
  end

  def test_retrieve_work_with_no_queues_waits_and_finds_nothing
    fetch = FetchTestClasses::Empty.new(capsule)
    slept = []
    fetch.define_singleton_method(:sleep) { |seconds| slept << seconds }

    assert_nil fetch.retrieve_work
    assert_equal [2], slept
  end

  def test_retrieve_work_finds_nothing_when_no_job_comes
    fetch = Sidekiq::BasicFetch.new(capsule)
    waits = []
    fetch.define_singleton_method(:redis) { |&block| block.call(Struct.new(:waits) { def blocking_call(*args) = (waits << args) && nil }.new(waits)) }

    assert_nil fetch.retrieve_work
    assert_equal [[2, "brpop", key("queue:a"), key("queue:held"), 2]], waits
  end

  def test_bulk_requeue_puts_the_jobs_back_on_their_queues
    fetch = Sidekiq::BasicFetch.new(capsule)
    units = [["a", "j1"], ["held", "j2"], ["a", "j3"]].map { |queue, job| Sidekiq::BasicFetch::UnitOfWork.new(key("queue:#{queue}"), job, capsule) }

    assert_nil fetch.bulk_requeue([])
    fetch.bulk_requeue(units)

    assert_equal %w[j1 j3], redis("LRANGE", key("queue:a"), 0, -1)
    assert_equal %w[j2], redis("LRANGE", key("queue:held"), 0, -1)
    assert_includes @log.string, "Pushed 3 jobs back to Redis"
  end

  # Robin's workers fetch from the queues config[:fetch_class]'s
  # queues_cmd lists: an instance of the class for each capsule.
  def test_fetch_class_chooses_the_queues_robins_workers_fetch_from
    sidekiq = Sidekiq::Config.new(config)

    assert_equal ["sidekiq/fetch"], recording_requires(sidekiq) { sidekiq[:fetch_class] = FetchTestClasses::Holding }
    other = config.capsule("other") { |c| c.queues = %w[held b] }

    assert_same FetchTestClasses::Holding, sidekiq[:fetch_class]
    assert_equal [["a"], ["b"]], [capsule.queue_order, other.queue_order]
    filter = config.queue_filter
    fetches = filter.instance_variable_get(:@fetches)

    assert_equal [capsule, other], fetches.keys
    assert_equal [FetchTestClasses::Holding], fetches.values.map(&:class).uniq
    capsule.queue_order

    assert_same fetches.fetch(capsule), filter.instance_variable_get(:@fetches).fetch(capsule)
    push("held", "h")
    push("a", "j")

    assert_equal "a", Robin::Fetcher.new(capsule, "me").fetch.queue
    assert_empty @log.string
    sidekiq["fetch_class"] = nil

    assert_nil config.queue_filter
    assert_empty @log.string
    assert_equal %w[a held], capsule.queue_order
  end

  def test_a_fetch_class_robin_neednt_or_cant_follow
    sidekiq = Sidekiq::Config.new(config)
    sidekiq[:fetch_class] = Sidekiq::BasicFetch

    assert_nil config.queue_filter
    assert_empty @log.string
    sidekiq[:fetch_class] = Class.new { def queues_cmd = [] }

    assert_nil config.queue_filter
    assert_match(/config\[:fetch_class\] #<Class:0x\h+> isn't a Sidekiq::BasicFetch: Robin fetches jobs itself, so it's ignored/, @log.string)
    sidekiq[:fetch_class] = "FetchTestClasses::Holding"

    assert_nil config.queue_filter
    assert_includes @log.string, "config[:fetch_class] FetchTestClasses::Holding isn't a Sidekiq::BasicFetch"
    sidekiq[:fetch_class] = FetchTestClasses::Rechecking

    assert_instance_of Sidekiq::FetchFilter, config.queue_filter
    assert_includes @log.string, "config[:fetch_class] FetchTestClasses::Rechecking: Robin fetches jobs from the queues its queues_cmd lists, without calling its retrieve_work"
    assert_equal ["a"], capsule.queue_order
  end

  def test_other_settings_are_kept_as_they_are
    sidekiq = Sidekiq::Config.new(config)
    sidekiq[:fetch_class] = FetchTestClasses::Holding
    filter = config.queue_filter
    sidekiq[:fetch_setup] = {x: 1}
    sidekiq["max_retries"] = 3

    assert_equal [{x: 1}, 3], [sidekiq[:fetch_setup], config.max_retries]
    assert_same filter, config.queue_filter
  end
end
