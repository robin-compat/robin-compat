# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "sidekiq-limit_fetch"

# What servers run as they start (kept here, as other tests clear the
# list).
LIMIT_FETCH_SERVER_BLOCK = Sidekiq.server_blocks.find { |block| block.source_location.first.end_with?("lib/sidekiq/limit_fetch.rb") }

class LimitFetchTest < RobinCompatTest
  cover "Sidekiq::LimitFetch*"
  cover "Sidekiq::Queue.[]"

  LimitFetch = Sidekiq::LimitFetch

  def setup
    super
    LimitFetch.instance_variable_set(:@queues, {})
    LimitFetch.instance_variable_set(:@running, Hash.new(0))
    @log = StringIO.new
    config.logger = Logger.new(@log)
  end

  def queue(name = "imports") = Sidekiq::Queue[name]

  def acquire(*queues) = LimitFetch::Global::Selector.acquire(queues, "")

  def over(queue_name = "imports")
    error = assert_raises(Robin::Limiter::OverLimit) { LimitFetch.within_limits(queue_name) { flunk "ran over its limit" } }
    error.limiter
  end

  def test_queues_are_the_same_each_time
    assert_equal "imports", Sidekiq::Queue[:imports].name
    assert_same queue, Sidekiq::Queue[:imports]
    assert_instance_of Sidekiq::Queue, queue
    assert_equal "imports", queue.name
    refute_same queue, queue("other")
  end

  # Kept where the gem keeps them, so they carry over.
  def test_limits_are_kept_where_the_gem_keeps_them
    assert_nil queue.limit
    assert_false queue.limit_changed?
    queue.limit = 3
    queue.process_limit = 1

    assert_equal [3, 1, true], [queue.limit, queue.process_limit, queue.limit_changed?]
    assert_equal ["3", "1"], [redis("GET", key("limit_fetch:limit:imports")), redis("GET", key("limit_fetch:process_limit:imports"))]
    assert_false queue("other").limit_changed?
    queue.limit = nil
    queue.process_limit = nil

    assert_equal [nil, nil], [queue.limit, queue.process_limit]
    assert_equal 0, redis("EXISTS", key("limit_fetch:limit:imports"), key("limit_fetch:process_limit:imports"))
    assert_true queue.limit_changed?
    assert_empty LimitFetch.settings([])
  end

  def test_fetches_take_from_queues_not_at_a_limit
    assert_equal %w[imports other], acquire("imports", "other")
    queue.limit = 1
    queue("other").limit = 0

    assert_equal %w[imports], acquire("imports", "other")
    LimitFetch.within_limits("imports") do
      assert_empty acquire("imports", "other")
    end

    assert_equal %w[imports], acquire("imports", "other")
  end

  def test_fetches_follow_process_limits
    queue.process_limit = 1
    queue("other").process_limit = 2
    LimitFetch.within_limits("imports") do
      assert_equal 1, LimitFetch.running("imports")
      assert_true queue.local_busy?
      assert_equal %w[other], acquire("imports", "other")
    end

    assert_equal [0, false], [LimitFetch.running("imports"), queue.local_busy?]
    assert_equal %w[imports other], acquire("imports", "other")
    # Lowered while more run than it now allows.
    LimitFetch.within_limits("other") do
      LimitFetch.within_limits("other") do
        queue("other").process_limit = 1

        assert_empty acquire("other")
      end
    end
  end

  # Counting a process's running jobs waits for other threads.
  def test_counting_running_jobs_takes_the_lock
    queue.process_limit = 2
    lock = LimitFetch.instance_variable_get(:@lock)
    started = Thread::Queue.new
    finish = Thread::Queue.new
    lock.lock
    job = Thread.new { LimitFetch.within_limits("imports") { started << :running && finish.pop } }
    sleep 0.3 # long enough to have counted it, but for the lock

    assert_equal 0, LimitFetch.running("imports"), "waits to count the job in"
    lock.unlock
    started.pop
    lock.lock
    finish << :done
    sleep 0.3

    assert_equal 1, LimitFetch.running("imports"), "waits to count the job out"
    lock.unlock
    job.join

    assert_equal 0, LimitFetch.running("imports")
  ensure
    lock.unlock if lock&.owned?
  end

  def test_a_queue_paused_for_a_while_isnt_fetched_from
    queue.pause_for_ms(60_000)

    assert_empty acquire("imports")
    assert_true queue.paused?
    assert_operator redis("PTTL", key("limit_fetch:pause:imports")), :>, 59_000
    assert_equal "1", redis("GET", key("limit_fetch:pause:imports")), "as the gem's tools read it"
    queue.unpause

    assert_equal %w[imports], acquire("imports")
    assert_false queue.paused?
  end

  def test_pausing_pauses_the_queue_in_robin
    queue.pause

    assert_true queue.paused?
    assert_true Robin::Queue.new("imports").paused?
    queue.unpause

    assert_false Robin::Queue.new("imports").paused?
  end

  def test_jobs_run_within_their_queues_limits
    queue.limit = 2
    queue.process_limit = 3

    assert_equal :ran, LimitFetch.within_limits("imports") { :ran }
    limiter = LimitFetch.within_limits("imports") { LimitFetch.within_limits("imports") { over } }

    assert_instance_of Robin::Limiter::Concurrent, limiter
    assert_equal ["limit_fetch:imports", 2, 0.0, 900.0, LimitFetch::RESCHEDULES],
      [limiter.name, limiter.limit, limiter.wait_timeout, limiter.lock_timeout, limiter.reschedule]
    assert_equal :free, LimitFetch.within_limits("other") { :free }
  end

  def test_a_process_limit_holds_jobs_back_in_this_process
    queue.process_limit = 2
    limiter = LimitFetch.within_limits("imports") { LimitFetch.within_limits("imports") { over } }

    assert_instance_of Robin::Limiter::Concurrent, limiter
    assert_equal ["limit_fetch:imports:process", 2, LimitFetch::RESCHEDULES], [limiter.name, limiter.limit, limiter.reschedule]
    queue.process_limit = 1

    assert_equal 0, LimitFetch.running("imports")
    assert_raises(ArgumentError) { LimitFetch.within_limits("imports") { raise ArgumentError } }
    assert_equal 0, LimitFetch.running("imports")
    queue.process_limit = 0

    assert_equal ["limit_fetch:imports:process", 1], over.then { |l| [l.name, l.limit] }
  end

  def test_a_limit_of_zero_holds_every_job_back
    queue.limit = 0

    assert_equal ["limit_fetch:imports", 1], over.then { |l| [l.name, l.limit] }
    assert_empty acquire("imports")
  end

  # Apps prepend to the selector (Dawarich's skips it while its queues
  # are empty).
  def test_the_selector_can_be_prepended_to
    namespaces = []
    hook = Module.new { define_method(:acquire) { |queues, namespace| (namespaces << namespace) && super(queues - ["skipped"], namespace) } }
    selector = LimitFetch::Global::Selector.singleton_class
    selector.prepend(hook)

    assert_equal %w[imports], LimitFetch.filter(nil).call(nil, %w[imports skipped])
    assert_equal [""], namespaces, "no namespace: queues are at queue:<name>"
    assert_nil LimitFetch::Global::Selector.release(%w[imports], "")
    included = Class.new { include LimitFetch::Global::Selector }.new

    assert_equal %w[imports], included.acquire(%w[imports], "")
    assert_nil included.release(%w[imports], "")
  ensure
    hook.remove_method(:acquire)
  end

  def test_the_filter_follows_the_fetchs_own
    queue.limit = 0
    previous = ->(capsule, queues) { queues - [capsule] }

    assert_equal %w[b], LimitFetch.filter(previous).call("a", %w[a b imports])
    assert_equal %w[a b], LimitFetch.filter(nil).call("a", %w[a b imports])
  end

  def sidekiq_config(**options)
    sidekiq = Sidekiq::Config.new(config)
    sidekiq.queues = %w[imports other]
    options.each { |key, value| sidekiq[key] = value }
    sidekiq
  end

  # As the gem does: a queue without one has none, unless this process
  # set its limit.
  def test_a_server_applies_its_limits_as_it_starts
    queue("other").limit = 4
    queue("other").process_limit = 9
    LimitFetch.start(sidekiq_config(limits: {imports: 2}, process_limits: {imports: 1}))

    assert_equal [2, 1], [queue.limit, queue.process_limit]
    assert_equal [4, nil], [queue("other").limit, queue("other").process_limit]
    LimitFetch.instance_variable_set(:@queues, {})
    LimitFetch.start(sidekiq_config)

    assert_equal [nil, nil, nil], [queue.limit, queue.process_limit, queue("other").limit]
    LimitFetch.instance_variable_set(:@queues, {})
    LimitFetch.start(sidekiq_config(limits: {"imports" => 5}, process_limits: {"imports" => 2}, blocking: nil))

    assert_equal [5, 2], [queue.limit, queue.process_limit]
    assert_empty @log.string
    LimitFetch.start(sidekiq_config(blocking: ["imports"]))

    assert_includes @log.string, "sidekiq-limit_fetch's :blocking queues aren't followed"
  end

  # A server's config, keeping the blocks it's given to run as it starts
  # (rather than adding them to the config's).
  class StartingConfig < SimpleDelegator
    def startup = @startup ||= []

    def on(event, &block) = (event == :startup) ? startup << block : super
  end

  def test_servers_run_jobs_within_the_limits
    sidekiq = StartingConfig.new(sidekiq_config(limits: {"imports" => 0}))
    config.queue_filter = ->(_capsule, queues) { queues - ["other"] }
    LIMIT_FETCH_SERVER_BLOCK.call(sidekiq)
    sidekiq.startup.each(&:call)

    assert_includes config.server_middleware.map(&:klass), LimitFetch::Middleware
    assert_empty config.queue_filter.call(nil, %w[imports other])
    payload = {"class" => "HardJob", "jid" => "j1", "args" => [], "queue" => "imports"}

    assert_nil(config.server_middleware.invoke(Object.new, payload, "imports") { flunk "ran over its limit" })
    assert_equal ["j1"], redis("ZRANGE", key("schedule"), 0, -1).map { |raw| JSON.parse(raw).fetch("jid") }
    assert_equal :ran, LimitFetch::Middleware.new.call(nil, payload, "free") { :ran }
  end

  def test_busy_counts_the_queues_running_jobs
    redis("SADD", key("processes"), "host:1")
    redis("HSET", key("host:1"), "info", JSON.generate({"identity" => "host:1"}), "beat", 1, "busy", 2)
    {"t1" => "imports", "t2" => "imports", "t3" => "other"}.each do |tid, name|
      payload = JSON.generate({"class" => "HardJob", "args" => [], "jid" => tid, "queue" => name})
      redis("HSET", key("host:1:work"), tid, JSON.generate({"queue" => name, "payload" => payload, "run_at" => 1}))
    end

    assert_equal [2, 1, 0], [queue.busy, queue("other").busy, queue("idle").busy]
  end

  # Blocking isn't followed, which is logged.
  def test_blocking_is_logged
    assert_nil queue.block
    assert_includes @log.string, "Sidekiq::Queue#block (sidekiq-limit_fetch) isn't followed"
    assert_nil queue.block_except("other")
    assert_includes @log.string, "Sidekiq::Queue#block_except (sidekiq-limit_fetch) isn't followed"
    assert_raises(ArgumentError) { queue.block_except }
    assert_equal [nil, false], [queue.unblock, queue.blocking?]
    assert_equal %w[imports], acquire("imports")
  end

  def test_clearing_and_explaining_limits
    queue.limit = 2
    queue.process_limit = 1
    queue.pause_for_ms(60_000)

    assert_equal "Limit: 2\nProcess limit: 1\nBusy: 0\nPaused: true\n", queue.explain
    queue.clear_limits

    assert_equal "Limit: nil\nProcess limit: nil\nBusy: 0\nPaused: false\n", queue.explain
  end

  # Sidekiq::Queue[name] loads it (Dawarich sets limits so, in its web
  # process too).
  def test_sidekiq_queue_brackets_load_it
    code = 'require "sidekiq"; before = Sidekiq.autoload?(:LimitFetch); q = Sidekiq::Queue["imports"]; print [before, q.respond_to?(:limit=), Sidekiq.autoload?(:LimitFetch)].inspect'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal '["sidekiq/limit_fetch", true, nil]', out
  end
end
