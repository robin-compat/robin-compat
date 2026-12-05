# frozen_string_literal: true

require_relative "test_helper"
require "sidekiq-unique-jobs"
require "sidekiq_unique_jobs/rspec/matchers"
require "open3"

module UniqueJobsTestJobs
  class UntilExecuted
    include Sidekiq::Job

    sidekiq_options queue: "u", lock: :until_executed, lock_ttl: 600
  end

  class UntilExecuting < UntilExecuted
    sidekiq_options lock: :until_executing
  end

  # Picks its lock arguments with a class method.
  class ByMethod
    include Sidekiq::Job

    sidekiq_options queue: "u", lock: :until_executed, lock_args_method: :first_only

    def self.first_only(args) = args.first(1)
  end

  # sidekiq-unique-jobs' default lock arguments method.
  class ByLockArgs
    include Sidekiq::Job

    sidekiq_options queue: "u", lock: :until_executed

    def self.lock_args(args) = args.first(1)
  end

  class Running
    include Sidekiq::Job

    sidekiq_options queue: "u", lock: :while_executing, lock_ttl: 30
  end

  # As GOV.UK's asset-manager scans an asset: a new push replaces the
  # one waiting.
  class Replacing
    include Sidekiq::Job

    sidekiq_options queue: "u", lock: :until_executing, on_client_conflict: :replace
  end

  # A conflict strategy an app adds, as Gumroad marks a dropped job for a
  # trailing run: it records the jobs it's called with.
  class Marking < SidekiqUniqueJobs::OnConflict::Strategy
    CALLS = []

    def call = CALLS << [item.fetch("args"), redis_pool]
  end

  # Not a Sidekiq job.
  class Plain
    def self.lock_args(args) = args.first(1)
  end
end

class UniqueJobsTest < RobinCompatTest
  include UniqueJobsTestJobs

  cover "Robin::Compat::UniqueJobs*"
  cover "SidekiqUniqueJobs*"
  cover "Sidekiq::Job*"

  def setup
    super
    Robin::Compat::UniqueJobs.instance_variable_set(:@config, nil)
    @log = StringIO.new
    config.logger = Logger.new(@log)
  end

  def queued(queue = "u") = redis("LRANGE", key("queue:#{queue}"), 0, -1).map { |raw| JSON.parse(raw) }

  def job_class(&) = Class.new { include Sidekiq::Job }.tap { |klass| klass.class_eval(&) }

  def test_a_lock_taken_at_push_is_a_robin_unique_lock
    2.times { UntilExecuted.perform_async(1) }
    UntilExecuted.perform_async(2)
    2.times { UntilExecuting.perform_async(1) }

    assert_equal [[[1], 600.0, "success"], [[2], 600.0, "success"], [[1], 600.0, "start"]],
      queued.reverse.map { |job| job.values_at("args", "unique_for", "unique_until") }
    assert_equal({"retry" => true, "queue" => "u", "lock" => "until_executing", "lock_ttl" => 600}, UntilExecuting.robin_sidekiq_options)
    assert_equal :until_executing, UntilExecuting.get_sidekiq_options["lock"]
    refute_match(/WARN/, @log.string)
  end

  def test_each_lock_type_is_released_as_sidekiq_unique_jobs_releases_it
    releases = %w[until_executed until_executing until_and_while_executing until_expired while_executing nope].map do |lock|
      Robin::Compat::UniqueJobs.options({"lock" => lock})["unique_until"]
    end

    assert_equal ["success", "start", "start", "success", nil, nil], releases
    assert_equal({}, Robin::Compat::UniqueJobs.options({}))
  end

  # lock_ttl, then lock_expiration, then SidekiqUniqueJobs.config.lock_ttl,
  # then a month; a class's own unique_for (Enterprise's) wins.
  def test_the_lock_lasts_its_lock_ttl
    ttl = ->(options) { Robin::Compat::UniqueJobs.options({"lock" => "until_executed"}.merge(options))["unique_for"] }

    assert_equal [5.0, 7.0, 30 * 86_400], [ttl.call("lock_ttl" => 5, "lock_expiration" => 6), ttl.call("lock_expiration" => "7"), ttl.call({})]
    SidekiqUniqueJobs.config.lock_ttl = 8

    assert_equal [8.0, 30 * 86_400, 9], [ttl.call({}), ttl.call("lock_ttl" => ->(_args) { 1 }), ttl.call("unique_for" => 9)]
  end

  # Apps log through it (Publishing API does, in its Sidekiq web page):
  # Sidekiq's logger, as the gem's is by default.
  def test_it_logs_to_sidekiqs_logger
    assert_same Sidekiq.logger, SidekiqUniqueJobs.logger
  end

  # An initializer's reflections are kept, so it runs, and that Robin
  # doesn't call them is logged.
  def test_reflections_are_kept_and_not_called
    logged = StringIO.new
    config.logger = Logger.new(logged)
    duplicate = ->(_job) {}
    SidekiqUniqueJobs.reflect do |on|
      on.duplicate(&duplicate)
      on.lock_failed { |_job| nil }
    end

    assert_equal %i[duplicate lock_failed], SidekiqUniqueJobs.reflections.handlers.keys
    assert_same duplicate, SidekiqUniqueJobs.reflections.handlers[:duplicate]
    assert_same SidekiqUniqueJobs.reflections, SidekiqUniqueJobs.reflections
    assert_includes logged.string, "sidekiq-unique-jobs' reflections (SidekiqUniqueJobs.reflect) aren't called on Robin"
    assert_respond_to SidekiqUniqueJobs.reflections, :anything
    assert_raises(NoMethodError) { SidekiqUniqueJobs.reflections.duplicate }
    assert_raises(NoMethodError) { SidekiqUniqueJobs.reflections.duplicate(1) { nil } }
  ensure
    SidekiqUniqueJobs.instance_variable_set(:@reflections, nil)
  end

  def test_turned_off_it_takes_no_locks
    SidekiqUniqueJobs.configure { |c| c.enabled = false }
    2.times { UntilExecuted.perform_async(1) }

    assert_equal [nil, nil], queued.map { |job| job["unique_for"] }
  end

  # A class's options are built from its superclass's and stored as they
  # were given: only the push gets Robin's unique options.
  def test_a_subclass_keeps_its_own_lock
    child = Class.new(UntilExecuting) { sidekiq_options lock: :until_executed }

    assert_equal "success", child.robin_options["unique_until"]
    assert_equal "start", UntilExecuting.robin_options["unique_until"]
    refute(Robin::Compat::UniqueJobs.untranslated { child.robin_options }.key?("unique_until"))
    refute child.robin_options(retry: 2).key?("unique_until")
    assert_equal "success", child.robin_options["unique_until"]
  end

  def test_lock_arguments_are_picked_as_sidekiq_unique_jobs_picks_them
    by_proc = job_class { sidekiq_options lock: :until_executed, lock_args_method: ->(args) { args.last(1) } }
    by_unique_args_method = job_class { sidekiq_options lock: :until_executed, unique_args_method: ->(args) { args.first(1) } }
    by_unique_args = job_class do
      sidekiq_options lock: :until_executed
      define_singleton_method(:unique_args) { |args| args.first(1) }
    end
    missing = job_class { sidekiq_options lock: :until_executed, lock_args_method: "nowhere" }
    unlocked = job_class do
      sidekiq_options unique_for: 60
      define_singleton_method(:lock_args) { |_args| :unused }
    end

    assert_equal [[2], [1], [1], [1], [1], [1, 2], [1, 2], [1, 2]],
      [by_proc, by_unique_args_method, by_unique_args, ByMethod, ByLockArgs, missing, unlocked, UntilExecuted].map { |klass| klass.robin_unique_args([1, 2]) }
    2.times { |i| ByMethod.perform_async(1, i) }

    assert_equal 1, queued.size
  end

  def test_options_it_doesnt_follow_are_warned_about
    job_class { sidekiq_options lock: :until_expired }
    job_class { sidekiq_options lock: :nope }
    job_class { sidekiq_options lock: :until_executed, on_conflict: :replace }
    job_class { sidekiq_options lock: :until_executed, on_conflict: {client: :log, server: :reschedule} }
    job_class { sidekiq_options lock: :until_executed, on_conflict: {"client" => :reject}, on_server_conflict: :raise }
    job_class { sidekiq_options lock: :until_executed, on_client_conflict: :replace }
    job_class { sidekiq_options lock: :until_executed, unique_across_queues: true, unique_across_workers: true }
    job_class { sidekiq_options lock: :until_executed, lock_ttl: ->(_args) { 1 } }
    job_class { sidekiq_options lock: :while_executing, on_conflict: :log, unique_across_queues: false, lock_ttl: 5 }
    job_class { sidekiq_options lock: :while_executing, unique_across_queues: true }
    job_class { sidekiq_options lock: :until_executed, unique_across_queues: false, unique_across_workers: false }
    job_class { sidekiq_options lock: :until_executing, on_conflict: {client: :log, server: :log} }
    job_class { sidekiq_options queue: "q" }
    warnings = @log.string.lines.map { |line| line[/sidekiq-unique-jobs' (.*)/, 1] }

    assert_equal [
      "an until_expired lock is released when the job succeeds, not when its lock_ttl ends",
      "lock :nope isn't one of sidekiq-unique-jobs' lock types, so no lock is taken",
      "server conflict strategy :replace isn't followed: a duplicate is dropped",
      "client conflict strategy :reject isn't followed: a duplicate is dropped",
      "unique_across_queues isn't followed for a lock taken at push: those are by class, queue and arguments",
      "unique_across_workers isn't followed: jobs are unique by class, queue and arguments",
      "a lock_ttl Proc isn't followed: the lock lasts 30 days"
    ], warnings
    assert(@log.string.lines.all? { |line| line.include?("WARN -- : #<Class:0x") })
  end

  def test_an_active_job_lock_is_warned_about
    klass = Class.new
    Robin::Compat::UniqueJobs.check_active_job(klass, {"queue" => "q"})

    assert_empty @log.string
    Robin::Compat::UniqueJobs.check_active_job(klass, {"lock" => :until_executed})

    assert_includes @log.string, "#{klass}: sidekiq-unique-jobs doesn't make Active Job jobs unique (each has a new job_id), " \
      "and neither does robin-compat; robin_options unique_for: does"
  end

  # As asset-manager's tests turn locks on for one test, and back off.
  def test_use_config_sets_settings_for_the_block
    SidekiqUniqueJobs.config.enabled = false
    SidekiqUniqueJobs.use_config(enabled: true, lock_ttl: 5) { UntilExecuted.perform_async(1) }

    assert_raises(ArgumentError) { SidekiqUniqueJobs.use_config(enabled: true) { raise ArgumentError } }
    UntilExecuted.perform_async(1)

    assert_equal [[nil, [1]], [600.0, [1]]], queued.map { |job| job.values_at("unique_for", "args") }
    assert_equal [false, nil], [SidekiqUniqueJobs.config.enabled, SidekiqUniqueJobs.config.lock_ttl]
  end

  # A push whose lock another job holds replaces that job, waiting in its
  # queue, the schedule or the retries, as sidekiq-unique-jobs' replace
  # strategy does. Other jobs, and classes that don't replace, are left.
  def test_a_replacing_push_deletes_the_job_holding_its_lock
    first = Replacing.perform_async(1)
    Replacing.perform_async(2)
    second = Replacing.perform_async(1)

    refute_equal first, second
    assert_equal [[[1], second], [[2], nil]], queued.map { |job| [job["args"], (job["jid"] if job["args"] == [1])] }
    later = Replacing.perform_in(60, 3)
    retrying = Replacing.perform_in(60, 4)
    redis("ZREM", key("schedule"), redis("ZRANGE", key("schedule"), 0, -1).find { |raw| raw.include?(retrying) })
    redis("ZADD", key("retry"), 1, JSON.generate({"class" => Replacing.name, "args" => [4], "jid" => retrying, "queue" => "u"}))
    Replacing.perform_async(3)
    Replacing.perform_async(4)

    assert_equal [0, 0], [redis("ZCARD", key("schedule")), redis("ZCARD", key("retry"))]
    assert_equal [[4], [3], [1], [2]], queued.map { |job| job["args"] }
    refute_includes queued.map { |job| job["jid"] }, later
    UntilExecuted.perform_async(1)

    assert_nil UntilExecuted.perform_async(1)
  end

  # Pushed to another Redis, it replaces the job there; and a lock option
  # pushed with the job (as a Symbol, before its round trip) replaces too.
  def test_replacing_on_another_config_and_with_a_pushed_lock
    other = Robin::Config.new
    other.redis = {url: REDIS_URL}
    other.key_prefix = "#{key_prefix_for_test}other:"
    other.internal_key_prefix = "#{key_prefix_for_test}other:robin:"
    client = Robin::Client.new(config: other)
    client.push("class" => Replacing, "args" => [1])
    replacement = client.push("class" => Replacing, "args" => [1])
    client.push("class" => Replacing, "args" => [2], "at" => 60)
    client.push("class" => Replacing, "args" => [2])
    retrying = client.push("class" => Replacing, "args" => [3], "at" => 60)
    redis("ZREM", key("other:schedule"), redis("ZRANGE", key("other:schedule"), 0, -1).find { |raw| raw.include?(retrying) })
    redis("ZADD", key("other:retry"), 1, JSON.generate({"class" => Replacing.name, "args" => [3], "jid" => retrying, "queue" => "u"}))
    client.push("class" => Replacing, "args" => [3])
    item = {"class" => UntilExecuted, "args" => [5], "lock" => :until_executing, "on_client_conflict" => :replace}
    2.times { Sidekiq::Client.push(item) }

    assert_equal [3, 0, 0], [redis("LLEN", key("other:queue:u")), redis("ZCARD", key("other:schedule")), redis("ZCARD", key("other:retry"))]
    assert_includes redis("LRANGE", key("other:queue:u"), 0, -1).map { |raw| JSON.parse(raw)["jid"] }, replacement
    assert_equal [[5]], queued.map { |job| job["args"] }
  ensure
    other&.redis_pool&.shutdown
  end

  # Only for a lock taken at push: a lock of its own (unique_for) or none
  # (locks turned off) isn't replaced.
  def test_replacing_is_for_pushes_taking_a_sidekiq_unique_jobs_lock
    own = job_class { sidekiq_options queue: "u", unique_for: 60, on_conflict: :replace }
    Object.const_set(:ReplacingOwnLock, own)
    first = own.perform_async(1)

    assert_nil own.perform_async(1)
    held = Replacing.perform_async(1)
    SidekiqUniqueJobs.config.enabled = false
    Replacing.perform_async(1)

    assert_equal [[1], [1], [1]], queued.map { |job| job["args"] }
    assert_equal [first, held].sort, (queued.map { |job| job["jid"] } & [first, held]).sort
  ensure
    Object.send(:remove_const, :ReplacingOwnLock)
  end

  # A job holding the lock that isn't waiting (it was fetched, and holds
  # its lock until it starts) isn't replaced: the push is dropped, as the
  # gem drops it, and the lock stays.
  def test_a_push_whose_lock_is_held_by_a_job_not_waiting_is_dropped
    first = Replacing.perform_async(1)
    redis("RPOP", key("queue:u"))

    assert_nil Replacing.perform_async(1)
    assert_equal first, redis("GET", key("robin:unique:#{Robin::Unique.digest(Replacing.name, "u", [1])}"))
  end

  # Without a job holding its lock, a push looks no further: one round
  # trip more than one that doesn't replace.
  def test_a_push_with_its_lock_free_replaces_nothing
    assert_roundtrips(2) { UntilExecuting.perform_async(1) }
    assert_roundtrips(3) { Replacing.perform_async(1) }
  end

  # A holder waiting in its queue is found there, without looking in the
  # schedule and the retries.
  def test_a_holder_in_its_queue_is_found_there
    Replacing.perform_async(1)

    assert_roundtrips(6) { Replacing.perform_async(1) }
  end

  # In a bulk push, which claims its locks ahead, a job whose lock another
  # holds claims it again once that one is replaced.
  def test_a_bulk_push_replaces_too
    Replacing.perform_async(1)
    jids = Replacing.perform_bulk([[1], [2]])

    assert_equal jids.sort, queued.map { |job| job["jid"] }.sort
  end

  def test_conflict_strategies
    conflicts = ->(options) { Robin::Compat::UniqueJobs.conflicts(options).values }

    assert_equal [[nil, nil], [:replace, :replace], ["log", :raise], [nil, :raise], [:replace, :reject]],
      [{}, {"on_conflict" => :replace}, {"on_conflict" => {client: "log", server: :raise}}, {"on_conflict" => {server: :raise}},
        {"on_conflict" => :log, "on_client_conflict" => :replace, "on_server_conflict" => :reject}].map(&conflicts)
    assert_true Robin::Compat::UniqueJobs.replace?({"on_conflict" => {"client" => "replace"}})
    assert_true Robin::Compat::UniqueJobs.replace?({"on_client_conflict" => :replace})
    assert_false Robin::Compat::UniqueJobs.replace?({"on_server_conflict" => :replace})
  end

  # Digests#delete_by_pattern deletes the locks (asset-manager's tests
  # clear them all with "*").
  def test_digests_delete_by_pattern
    UntilExecuted.perform_async(1)
    UntilExecuted.perform_async(2)
    redis("SET", Robin::Compat::UniqueJobs.runtime_key(config, Running, payload, "u"), "j1")
    digest = redis("KEYS", key("robin:unique:*")).first.delete_prefix(key("robin:unique:"))

    assert_equal 1, SidekiqUniqueJobs::Digests.new.delete_by_pattern(digest)
    redis("SET", key("robin:other"), "kept")

    assert_equal 2, SidekiqUniqueJobs::Digests.new(config: config).delete_by_pattern("*", count: 1)
    assert_empty redis("KEYS", key("*unique*"))
    assert_equal "kept", redis("GET", key("robin:other"))
    assert_equal 0, SidekiqUniqueJobs::Digests.new.delete_by_pattern("*")
  end

  def runtime_lock
    Robin::Compat::UniqueJobs::RuntimeLock.new.tap { |lock| lock.config = config }
  end

  def payload(args = [1], jid = "j1") = {"class" => Running.name, "jid" => jid, "args" => args, "lock" => "while_executing", "lock_ttl" => 30}

  # A job whose twin is running is dropped, as sidekiq-unique-jobs drops it.
  def test_a_runtime_lock_drops_a_job_whose_twin_is_running
    lock = runtime_lock
    ran = []
    key = Robin::Compat::UniqueJobs.runtime_key(config, Running, payload, "u")

    assert_equal key("robin:uniquejobs:#{Digest::SHA256.hexdigest(JSON.generate([Running.name, "u", [1]]))}:run"), key
    result = lock.call(Running.new, payload, "u") do
      assert_equal "j1", redis("GET", key)
      assert_in_delta 30_000, redis("PTTL", key), 1_000
      assert_nil(lock.call(Running.new, payload([1], "j2"), "u") { ran << :twin })
      lock.call(Running.new, payload([2], "j3"), "u") { ran << :other }
      ran << :first
    end

    assert_equal [:other, :first], ran
    assert_equal [:other, :first], result
    assert_equal 0, redis("EXISTS", key)
    assert_includes @log.string, "dropped #{Running} jid=j2: a job with the same lock is running (sidekiq-unique-jobs' while_executing)"
  end

  def test_a_runtime_lock_goes_when_its_job_fails_and_stays_if_another_took_it
    key = Robin::Compat::UniqueJobs.runtime_key(config, Running, payload, "u")

    assert_raises(ArgumentError) { runtime_lock.call(Running.new, payload, "u") { raise ArgumentError } }
    assert_equal 0, redis("EXISTS", key)
    runtime_lock.call(Running.new, payload, "u") { redis("SET", key, "j9") }

    assert_equal "j9", redis("GET", key)
    runtime_lock.call(Running.new, payload.except("lock_ttl"), "v") { assert_in_delta 3_600_000, redis("PTTL", Robin::Compat::UniqueJobs.runtime_key(config, Running, payload, "v")), 1_000 }
  end

  # With unique_across_queues, a runtime lock covers its job's twins in
  # every queue, as Gumroad's receipt jobs' does.
  def test_a_runtime_lock_across_queues
    across = payload.merge("unique_across_queues" => true)
    ran = []
    runtime_lock.call(Running.new, across, "u") do
      runtime_lock.call(Running.new, across.merge("jid" => "j2"), "v") { ran << :twin }
      runtime_lock.call(Running.new, payload([1], "j3"), "v") { ran << :per_queue }
    end

    assert_equal [:per_queue], ran
    assert_equal Robin::Compat::UniqueJobs.runtime_key(config, Running, across, "u"), Robin::Compat::UniqueJobs.runtime_key(config, Running, across, "v")
    per_queue = payload.merge("unique_across_queues" => false)

    refute_equal Robin::Compat::UniqueJobs.runtime_key(config, Running, per_queue, "u"), Robin::Compat::UniqueJobs.runtime_key(config, Running, per_queue, "v")
  end

  def test_runtime_locks_are_for_runtime_lock_types_while_enabled
    applies = ->(lock) { Robin::Compat::UniqueJobs::RuntimeLock.applies?(nil, {"lock" => lock}, "q") }

    assert_equal [true, true, false, false], ["while_executing", "until_and_while_executing", "until_executed", nil].map(&applies)
    assert_false Robin::Compat::UniqueJobs::RuntimeLock.applies?(nil, {}, "q")
    assert_true config.server_middleware.exists?(Robin::Compat::UniqueJobs::RuntimeLock)
    SidekiqUniqueJobs.config.enabled = false

    assert_false applies.call("while_executing")
  end

  def test_its_interface_takes_the_gems_settings
    seen = nil
    SidekiqUniqueJobs.configure do |c|
      seen = c
      c.reaper = :ruby
      c.lock_ttl = 50
    end

    assert_same Robin::Compat::UniqueJobs.config, seen
    assert_same seen, SidekiqUniqueJobs.config
    assert_equal [:ruby, nil, 50.0, true], [seen.reaper, seen.reaper_count, Robin::Compat::UniqueJobs.ttl({}), seen.enabled]
    assert_true seen.respond_to?(:anything)
    assert_raises(NoMethodError) { seen.reaper(1) }
    assert_raises(NoMethodError) { seen.send(:reaper=) }
    assert_equal :pushed, SidekiqUniqueJobs::Middleware::Client.new.call(1, 2, 3, 4) { :pushed }
    assert_equal :ran, SidekiqUniqueJobs::Middleware::Server.new.call(nil, {}, "q") { :ran }
    assert_nil SidekiqUniqueJobs::Server.configure(config)
    assert_false require("sidekiq_unique_jobs"), "sidekiq-unique-jobs loads it"
  end

  # have_valid_sidekiq_options passes for the lock options
  # sidekiq-unique-jobs takes, and says what's wrong with others.
  def test_the_rspec_matcher_validates_lock_options
    matchers = Object.new.extend(SidekiqUniqueJobs::RSpec::Matchers)
    job = ->(**options) { Class.new { include Sidekiq::Job }.tap { |c| c.sidekiq_options(**options) } }
    valid = ->(klass) { matchers.have_valid_sidekiq_options.matches?(klass) }

    assert valid.call(UniqueJobsTestJobs::UntilExecuted)
    assert valid.call(job.call(lock: :until_executing, on_conflict: :log))
    assert valid.call(job.call(lock: :while_executing, on_conflict: {client: :reject, server: "reschedule"}))
    refute valid.call(job.call(on_conflict: :log)), "no lock"
    refute valid.call(job.call(lock: :until_executing, on_conflict: :ignore))
    matcher = matchers.have_valid_sidekiq_options(:anything)
    bad = job.call(lock: :sometimes, on_conflict: {client: :log, server: :drop})

    refute matcher.matches?(bad)
    assert_equal "Expected #{bad} to have valid sidekiq options but found the following problems:\n" \
      "lock: :sometimes isn't a lock type\non_conflict: drop isn't a strategy\n", matcher.failure_message
    assert_equal "have valid sidekiq options", matcher.description
  end

  # Where RSpec is loaded, its examples get the matcher.
  def test_the_rspec_matcher_is_included_where_rspec_is_loaded
    included = []
    rspec = Object.new
    rspec.define_singleton_method(:configure) { |&block| block.call(Struct.new(:modules) { def include(mod) = modules << mod }.new(included)) }
    SidekiqUniqueJobs::RSpec::Matchers.include_in(rspec)

    assert_equal [SidekiqUniqueJobs::RSpec::Matchers], included
    assert_nil SidekiqUniqueJobs::RSpec::Matchers.include_in(nil), "without RSpec"
  end

  # Its testing file turns on Sidekiq's fake mode and loads the matcher,
  # as the gem's does.
  def test_its_testing_file_turns_on_fake_mode
    code = 'require "sidekiq_unique_jobs/testing"; p [Sidekiq::Testing.mode, SidekiqUniqueJobs::RSpec::Matchers.instance_method(:have_valid_sidekiq_options).owner]'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal "[:fake, SidekiqUniqueJobs::RSpec::Matchers]\n", out
  end

  # With it, clearing a class's jobs in fake mode releases their locks,
  # and clearing all jobs deletes every lock, as Octobox's tests count on
  # after each test.
  def test_its_testing_file_releases_locks_as_jobs_are_cleared
    code = <<~RUBY
      require "sidekiq_unique_jobs/testing"
      Robin.config.redis = {url: #{REDIS_URL.dump}}
      Robin.config.internal_key_prefix = #{key("sub:robin:").dump}
      class Locked
        include Sidekiq::Job
        sidekiq_options lock: :until_executed
      end
      locks = -> { Robin.config.redis { |c| c.call("KEYS", #{key("sub:robin:unique:*").dump}).size } }
      Locked.perform_async(1)
      Locked.perform_async(2)
      before = locks.call
      Locked.clear
      Locked.perform_async(1)
      Sidekiq::Worker.clear_all
      p [before, Locked.perform_async(1).nil?, locks.call]
    RUBY
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal "[2, false, 1]\n", out.lines.last
  end

  # Clearing a class's jobs releases the locks each holds, then clears
  # them.
  def test_clear_releases_the_jobs_locks
    UntilExecuted.perform_async(1)
    UntilExecuted.perform_async(2)
    ByLockArgs.perform_async(3)
    calls = []
    jobs = [1, 2].map { |n| {"class" => UntilExecuted.name, "queue" => "u", "args" => [n], "jid" => redis("GET", key("robin:unique:#{Robin::Unique.digest(UntilExecuted.name, "u", [n])}"))} }
    klass = Class.new { define_method(:clear) { calls << :cleared } }
    klass.prepend(SidekiqUniqueJobs::Testing::Clear)
    cleared = klass.new
    cleared.define_singleton_method(:jobs) { jobs }

    assert_equal [:cleared], cleared.clear
    assert_equal 1, redis("KEYS", key("robin:unique:*")).size
    assert_equal [:cleared], calls
  end

  def test_clear_all_deletes_every_lock_after_clearing
    UntilExecuted.perform_async(1)
    ByLockArgs.perform_async(3)
    order = []
    locks = -> { redis("KEYS", key("robin:unique:*")).size }
    cleared = Object.new
    cleared.define_singleton_method(:clear_all) { order << locks.call }
    cleared.singleton_class.prepend(SidekiqUniqueJobs::Testing::ClearAll)

    assert_equal 2, cleared.clear_all
    assert_equal [2], order
    assert_empty redis("KEYS", key("robin:unique:*"))
  end

  def test_its_web_file_loads
    load File.expand_path("../lib/sidekiq_unique_jobs/web.rb", __dir__)

    assert_includes @log.string, "sidekiq_unique_jobs/web: Robin's dashboard doesn't show unique job locks"
  end

  # It loads Sidekiq::Web, as the gem's does: Ruby Toolbox's routes
  # require only it before mounting the dashboard.
  def test_its_web_file_loads_sidekiq_web
    code = 'require "sidekiq_unique_jobs/web"; p defined?(Sidekiq::Web)'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal "\"constant\"\n", out.lines.last
  end

  def with_marking
    Marking::CALLS.clear
    SidekiqUniqueJobs.config.add_strategy("mark", Marking)
    yield
  ensure
    Marking::CALLS.clear
    %i[Marked Own].each { |name| UniqueJobsTestJobs.send(:remove_const, name) if UniqueJobsTestJobs.const_defined?(name, false) }
  end

  # A job class named +name+ (Robin's digests name a job's class), with
  # +options+.
  def named_job(name, **options)
    UniqueJobsTestJobs.const_set(name, Class.new { include Sidekiq::Job }).tap { |klass| klass.sidekiq_options(**options) }
  end

  # A push dropped because another job holds its lock calls the strategy
  # an app added and named, as sidekiq-unique-jobs does.
  def test_a_strategy_an_app_adds_is_called_for_a_dropped_push
    with_marking do
      marked = named_job(:Marked, queue: "u", lock: :until_executing, on_conflict: :mark)
      2.times { marked.perform_async(1) }
      marked.perform_async(2)
      UntilExecuted.perform_async(1)
      UntilExecuted.perform_async(1)

      assert_equal [[[1], nil]], Marking::CALLS
      assert_equal 3, queued.size
      refute_match(/WARN/, @log.string)
    end
  end

  # Only a push its lock dropped: not one with Robin's own unique_for,
  # one pushed while locks are off, nor one a later middleware stopped.
  def test_a_strategy_is_called_only_for_a_push_its_lock_dropped
    with_marking do
      own = named_job(:Own, queue: "u", on_conflict: "mark", unique_for: 60)
      2.times { own.perform_async(1) }
      marked = named_job(:Marked, queue: "u", lock: :until_executing, on_conflict: "mark")
      SidekiqUniqueJobs.config.enabled = false
      2.times { marked.perform_async(1) }

      assert_equal 3, queued.size
      config.client_middleware { |chain| chain.add(Class.new { def call(*) = nil }) }
      2.times { marked.perform_async(1) }
      SidekiqUniqueJobs.config.enabled = true
      2.times { marked.perform_async(2) }

      assert_empty Marking::CALLS
      assert_equal 3, queued.size
      refute_match(/WARN/, @log.string)
    end
  end

  def test_a_strategy_is_called_for_a_job_whose_twin_is_running
    with_marking do
      marked = payload.merge("on_conflict" => {"server" => "mark"})
      runtime_lock.call(Running.new, marked, "u") do
        runtime_lock.call(Running.new, marked.merge("jid" => "j2"), "u") { flunk }
      end

      assert_equal [[[1], nil]], Marking::CALLS
    end
  end

  def test_strategies_an_app_adds
    strategies = SidekiqUniqueJobs.config.strategies

    assert_empty strategies
    assert_predicate strategies, :frozen?
    SidekiqUniqueJobs.config.add_strategy("mark", Marking)
    SidekiqUniqueJobs.config.add_strategy(:other, Object)

    assert_equal({mark: Marking, other: Object}, SidekiqUniqueJobs.config.strategies)
    assert_predicate SidekiqUniqueJobs.config.strategies, :frozen?
    assert_empty strategies
    assert_same Marking, Robin::Compat::UniqueJobs.strategy({"on_conflict" => "mark"}, "client")
    assert_nil Robin::Compat::UniqueJobs.strategy({"on_conflict" => "log"}, "client")
    assert_nil Robin::Compat::UniqueJobs.strategy({}, "server")
  end

  def test_the_strategy_base
    strategy = SidekiqUniqueJobs::OnConflict::Strategy.new({"args" => [1]})

    assert_equal [{"args" => [1]}, nil], [strategy.item, strategy.redis_pool]
    assert_equal :pool, SidekiqUniqueJobs::OnConflict::Strategy.new({}, :pool).redis_pool
    assert_false strategy.replace?
    error = assert_raises(NotImplementedError) { strategy.call }
    assert_equal "needs to be implemented in child class", error.message
  end

  def test_lock_args_and_lock_digest_of_a_job_hash
    item = {"class" => ByLockArgs.name, "queue" => "u", "args" => [1, 2]}

    assert_equal [1], SidekiqUniqueJobs::LockArgs.call(item)
    assert_equal [1, 2], SidekiqUniqueJobs::LockArgs.call(item.merge("class" => Plain.name))
    assert_equal [1, 2], SidekiqUniqueJobs::LockArgs.call(item.merge("class" => UntilExecuted))
    digest = SidekiqUniqueJobs::LockDigest.call(item)

    assert_equal Robin::Unique.digest(ByLockArgs.name, "u", [1]), digest
    assert_equal digest, SidekiqUniqueJobs::LockDigest.call(item.merge("args" => [1, 3]))
    refute_equal digest, SidekiqUniqueJobs::LockDigest.call(item.merge("args" => [2, 2]))
    assert_equal Robin::Unique.digest(ByLockArgs.name, "default", [1]), SidekiqUniqueJobs::LockDigest.call(item.except("queue"))
    assert_equal Robin::Unique.digest(ByLockArgs.name, "u", [1]), SidekiqUniqueJobs::LockDigest.call(item.merge("class" => ByLockArgs))
    assert_equal Robin::Unique.digest(ByLockArgs.name, nil, [1]), SidekiqUniqueJobs::LockDigest.call(item.merge("unique_across_queues" => true))
    assert_equal Robin::Unique.digest(Plain.name, nil, [1, 2]), SidekiqUniqueJobs::LockDigest.call(item.merge("class" => Plain.name, "unique_across_queues" => true))
    assert_equal Robin::Unique.digest(Plain.name, "u", [1, 2]), SidekiqUniqueJobs::LockDigest.call(item.merge("class" => Plain.name))
    across = job_class { sidekiq_options lock: :while_executing, unique_across_queues: true }
    UniqueJobsTestJobs.const_set(:Across, across)

    assert_equal Robin::Unique.digest("UniqueJobsTestJobs::Across", nil, [1]),
      SidekiqUniqueJobs::LockDigest.call({"class" => "UniqueJobsTestJobs::Across", "queue" => "u", "args" => [1]})
  ensure
    UniqueJobsTestJobs.send(:remove_const, :Across) if UniqueJobsTestJobs.const_defined?(:Across, false)
  end

  # With on_conflict server: :raise, a job whose twin is running raises
  # (and is retried), and with :reschedule it's pushed again in 5 seconds
  # on its queue, as sidekiq-unique-jobs does.
  def test_a_runtime_lock_raises_or_reschedules_a_twin
    key = Robin::Compat::UniqueJobs.runtime_key(config, Running, payload, "u")
    error = runtime_lock.call(Running.new, payload, "u") do
      assert_raises(SidekiqUniqueJobs::Conflict) { runtime_lock.call(Running.new, payload([1], "j2").merge("on_conflict" => {"server" => "raise"}), "u") { flunk } }
    end

    assert_equal "Item with the key: #{key} is already scheduled or processing", error.message
    assert_kind_of SidekiqUniqueJobs::UniqueJobError, error
    assert_kind_of StandardError, error
    assert_equal "Item with the key:  is already scheduled or processing", SidekiqUniqueJobs::Conflict.new({}).message
    rescheduled = payload([1], "j3").merge("on_server_conflict" => :reschedule)
    across = {"unique_across_queues" => true}
    result = runtime_lock.call(Running.new, payload.merge(across), "u") { runtime_lock.call(Running.new, rescheduled.merge(across), "v") { flunk } }

    assert_nil result
    job, at = redis("ZRANGE", key("schedule"), 0, -1, "WITHSCORES")

    assert_equal [Running.name, "v", [1]], JSON.parse(job).values_at("class", "queue", "args")
    assert_in_delta Time.now.to_f + 5, Float(at), 2
    assert_includes @log.string, "rescheduled #{Running} jid=j3: a job with the same lock is running (sidekiq-unique-jobs' while_executing)"
    refute_includes @log.string, "dropped"
  end

  # Unlockable releases a job's locks: unlock only while that job holds
  # them, delete! whichever job does.
  def test_unlockable_releases_a_jobs_locks
    UntilExecuted.perform_async(1)
    item = {"class" => UntilExecuted.name, "queue" => "u", "args" => [1], "jid" => "other"}
    run_key = Robin::Compat::UniqueJobs.runtime_key(config, UntilExecuted, item, "u")
    redis("SET", run_key, "other")

    assert_true SidekiqUniqueJobs::Unlockable.unlock(item)
    assert_equal 0, redis("EXISTS", run_key)
    assert_equal 1, redis("KEYS", key("robin:unique:*")).size
    assert_false SidekiqUniqueJobs::Unlockable.unlock(item)
    assert_true SidekiqUniqueJobs::Unlockable.delete!(item.except("jid").merge("class" => UntilExecuted))
    assert_empty redis("KEYS", key("robin:unique:*"))
    assert_false SidekiqUniqueJobs::Unlockable.delete!(item)
    ByLockArgs.perform_async(1, 2)

    assert_true SidekiqUniqueJobs::Unlockable.delete!({"class" => ByLockArgs.name, "queue" => "u", "args" => [1, 3]})
    UntilExecuting.perform_async(1)

    assert_false SidekiqUniqueJobs::Unlockable.delete!({"class" => UntilExecuting.name, "args" => [1]}), "another queue"
  end
end
