# frozen_string_literal: true

require_relative "test_helper"
require "sidekiq-throttled"

module ThrottledTestJobs
  class Sync
    include Sidekiq::Job
    include Sidekiq::Throttled::Job
  end

  class SyncChild < Sync; end

  class SyncGrandchild < SyncChild; end
end

# What servers run as they start (kept here, as other tests clear the
# list).
THROTTLED_SERVER_BLOCK = Sidekiq.server_blocks.find { |block| block.source_location.first.end_with?("lib/sidekiq/throttled.rb") }

class ThrottledTest < RobinCompatTest
  include ThrottledTestJobs

  cover "Sidekiq::Throttled*"

  def setup
    super
    Sidekiq::Throttled::Registry.instance_variable_set(:@strategies, {})
    Sidekiq::Throttled.instance_variable_set(:@config, nil)
    @log = StringIO.new
    config.logger = Logger.new(@log)
  end

  def teardown
    Sidekiq::Throttled::Registry.instance_variable_set(:@strategies, {})
    super
  end

  def strategy(**) = Sidekiq::Throttled::Strategy.new("Sync", **)

  # The limiter a held-back job is over (and what the observer was told).
  def over(strategy, args = [1])
    error = assert_raises(Robin::Limiter::OverLimit) { strategy.within_limits(args) { flunk "ran while throttled" } }
    error.limiter
  end

  def test_sidekiq_throttle_registers_its_class_strategy
    registry = Sidekiq::Throttled::Registry

    assert_true registry.empty?
    Sync.sidekiq_throttle(concurrency: {limit: 1})
    strategy = registry.get(Sync)

    assert_instance_of Sidekiq::Throttled::Strategy, strategy
    assert_false registry.empty?
    assert_same strategy, registry.get(Sync.name)
    assert_same strategy, registry.get(SyncChild)
    assert_same strategy, registry.get(SyncChild.name)
    assert_equal :found, registry.get(Sync) { |found| found.equal?(strategy) && :found }
    assert_nil registry.get("Nope") { flunk }
    assert_nil registry.get("Sidekiq")
    assert_nil registry.get("RUBY_VERSION")
    assert_same Sidekiq::Throttled::Job, Sidekiq::Throttled::Worker
    SyncChild.sidekiq_throttle(concurrency: {limit: 2})

    assert_same registry.get(SyncChild), registry.get(SyncGrandchild)
    refute_same strategy, registry.get(SyncGrandchild)
    anonymous = Class.new { include Sidekiq::Throttled::Job }
    anonymous.sidekiq_throttle(concurrency: {limit: 1})

    assert_instance_of Sidekiq::Throttled::Strategy, registry.get(anonymous)
  end

  def test_classes_can_share_a_strategy
    shared = Sidekiq::Throttled::Registry.add(:shared, threshold: {limit: 1, period: 60})
    Sync.sidekiq_throttle_as(:shared)

    assert_same shared, Sidekiq::Throttled::Registry.get(Sync)
    assert_same shared, Sidekiq::Throttled::Registry.get(:shared)
    error = assert_raises(RuntimeError) { SyncChild.sidekiq_throttle_as(:missing) }

    assert_equal "Strategy not found: missing", error.message
  end

  def test_a_concurrency_limit_holds_back_a_job_while_its_slots_are_taken
    seen = []
    limited = strategy(concurrency: {limit: 1}, observer: ->(kind, *args) { seen << [kind, args] })
    limiter = nil
    ran = limited.within_limits([1, 2]) do
      limiter = over(limited, [1, 2])
      :ran
    end

    assert_equal :ran, ran
    assert_equal ["throttled:Sync:concurrency", 1, 0.0, 900.0, Sidekiq::Throttled::RESCHEDULES],
      [limiter.name, limiter.limit, limiter.wait_timeout, limiter.lock_timeout, limiter.reschedule]
    assert_equal [[:concurrency, [1, 2]]], seen
    assert_equal :again, limited.within_limits([1, 2]) { :again }
    assert_in_delta 30.0, over(strategy(concurrency: {limit: 0, ttl: 30})).lock_timeout
  end

  def test_a_threshold_holds_back_jobs_over_its_count_in_its_period
    seen = []
    limited = strategy(threshold: {limit: 2, period: 60}, observer: ->(kind, *) { seen << kind })
    2.times { limited.within_limits([]) { nil } }
    limiter = over(limited, [])

    assert_equal ["throttled:Sync:threshold", 2, 60.0, 0.0, Sidekiq::Throttled::RESCHEDULES],
      [limiter.name, limiter.limit, limiter.interval, limiter.wait_timeout, limiter.reschedule]
    assert_equal [:threshold], seen
  end

  # Over its threshold, a job gives its concurrency slot back.
  def test_both_limits_are_checked_concurrency_first
    seen = []
    both = strategy(concurrency: {limit: 1}, threshold: {limit: 1, period: 60}, observer: ->(kind, *) { seen << kind })
    both.within_limits([]) { nil }

    assert_equal "throttled:Sync:threshold", over(both, []).name
    assert_equal "throttled:Sync:threshold", over(both, []).name
    assert_equal %i[threshold threshold], seen
  end

  # The observer hears of its strategy's limits, not of one the job used.
  def test_another_limiters_limit_is_raised_without_telling_the_observer
    seen = []
    limited = strategy(concurrency: {limit: 2}, observer: ->(kind, *) { seen << kind })
    other = Robin::Limiter.concurrent("other", 1)

    assert_raises(Robin::Limiter::OverLimit) { limited.within_limits([]) { raise Robin::Limiter::OverLimit, other } }
    assert_empty seen
  end

  def test_the_observer_hears_which_limit_held_a_job_back
    seen = []
    observer = ->(kind, *) { seen << kind }
    concurrent = strategy(concurrency: {limit: 1}, threshold: {limit: 9, period: 60}, observer: observer)
    concurrent.within_limits([]) { over(concurrent, []) }
    threshold = strategy(concurrency: {limit: 9}, threshold: [{limit: 9, period: 60}, {limit: 0, period: 60}], observer: observer)
    over(threshold, [])

    assert_equal %i[concurrency threshold], seen
  end

  def test_limits_periods_and_key_suffixes_may_depend_on_the_arguments
    dynamic = strategy(key_suffix: ->(id, *) { id },
      concurrency: [{limit: ->(id) { id }}, {limit: 9, key_suffix: ->(*) { "own" }}],
      threshold: {limit: 5, period: ->(id) { id * 10 }})
    limiters = []
    dynamic.within_limits([2]) do
      dynamic.within_limits([2]) { limiters << over(dynamic, [2]) }
    end

    assert_equal [["throttled:Sync:concurrency:2", 2]], limiters.map { |l| [l.name, l.limit] }
    names = []
    strategy(concurrency: {limit: 9, key_suffix: ->(*) { "own" }}, threshold: {limit: 0, period: ->(id) { id * 10 }})
      .then { |s| names << over(s, [3]).then { |l| [l.name, l.interval] } }

    assert_equal [["throttled:Sync:threshold", 30.0]], names
    suffixed = strategy(key_suffix: ->(id) { "k#{id}" }, threshold: {limit: 0, period: 60})

    assert_equal "throttled:Sync:threshold:k4", over(suffixed, [4]).name
  end

  # No limit (a Proc may say so) limits nothing. A limit of 0 holds every
  # job back.
  def test_no_limit_and_a_zero_limit
    free = strategy(concurrency: {limit: ->(*) {}}, threshold: {limit: nil, period: 1})

    assert_equal [:a, :b], [free.within_limits([]) { :a }, free.within_limits([]) { :b }]
    assert_equal 1, over(strategy(concurrency: [{limit: nil}, {limit: 0}])).limit
    assert_equal 1, over(strategy(threshold: [{limit: nil, period: 1}, {limit: 0, period: 1}])).limit
    seen = []
    held = strategy(concurrency: {limit: -1}, observer: ->(kind, *) { seen << kind })

    assert_equal 1, over(held).limit
    assert_equal [:concurrency], seen
  end

  def test_requeueing_to_another_queue_is_warned_about
    strategy(concurrency: {limit: 1}, requeue: {with: :schedule})

    assert_empty @log.string
    strategy(concurrency: {limit: 1}, requeue: {to: "slow"})

    assert_includes @log.string, "Sync: sidekiq-throttled's requeue to: isn't followed: a throttled job is rescheduled on its own queue"
  end

  def test_its_configuration_is_kept
    defaults = Sidekiq::Throttled.config

    assert_equal [1.0, 100, {with: :enqueue}], [defaults.cooldown_period, defaults.cooldown_threshold, defaults.default_requeue_options]
    seen = nil
    Sidekiq::Throttled.configure do |c|
      seen = c
      c.cooldown_period = 2.0
    end

    assert_same seen, Sidekiq::Throttled.config
    assert_equal [2.0, 100, {with: :enqueue}], [seen.cooldown_period, seen.cooldown_threshold, seen.default_requeue_options]
    assert_nil Sidekiq::Throttled.setup!
    klass = Class.new { include Sidekiq::Throttled::Job }

    assert_kind_of Sidekiq::Throttled::Job::ClassMethods, klass
  end

  def middleware = Sidekiq::Throttled::Middlewares::Server

  def test_the_middleware_runs_throttled_jobs_within_their_limits
    payload = {"class" => Sync.name, "args" => [1], "jid" => "j1"}
    wrapped = {"class" => "Sidekiq::ActiveJob::Wrapper", "wrapped" => Sync.name, "args" => [{"arguments" => [7]}]}

    assert_false middleware.applies?(nil, payload, "q")
    seen = []
    Sync.sidekiq_throttle(concurrency: {limit: 1}, observer: ->(_kind, *args) { seen << args })

    assert_equal [true, true, false], [payload, wrapped, {"class" => "Other"}].map { |job| middleware.applies?(nil, job, "q") }
    result = middleware.new.call(nil, payload, "q") do
      assert_raises(Robin::Limiter::OverLimit) { middleware.new.call(nil, wrapped, "q") { flunk } }
      assert_raises(Robin::Limiter::OverLimit) { middleware.new.call(nil, payload, "q") { flunk } }
      :done
    end

    assert_equal :done, result
    assert_equal [[7], [1]], seen
  end

  # In a server it runs inside Robin's limiter middleware, which
  # reschedules a job over a limit.
  def test_servers_run_jobs_through_it
    THROTTLED_SERVER_BLOCK.call(Sidekiq::Config.new(config))
    classes = config.server_middleware.map(&:klass)

    assert_operator classes.index(Robin::Limiter::ServerMiddleware), :<, classes.index(middleware)
    Sync.sidekiq_throttle(concurrency: {limit: 0})
    payload = {"class" => Sync.name, "jid" => "j1", "args" => [1], "queue" => "q"}

    assert_nil(config.server_middleware.invoke(Sync.new, payload, "q") { flunk "ran while throttled" })
    rescheduled = redis("ZRANGE", key("schedule"), 0, -1).map { |raw| JSON.parse(raw) }

    assert_equal [["j1", 1]], rescheduled.map { |job| job.values_at("jid", "limited") }
    assert_includes @log.string, "over limit \"throttled:#{Sync.name}:concurrency\"; rescheduled"
  end

  def test_its_web_file_loads
    load File.expand_path("../lib/sidekiq/throttled/web.rb", __dir__)

    assert_includes @log.string, "sidekiq/throttled/web: Robin's dashboard shows throttling on its Limiters page"
  end
end
