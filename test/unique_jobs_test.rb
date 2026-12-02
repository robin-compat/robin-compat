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
    job_class { sidekiq_options lock: :until_executed, unique_across_queues: true, unique_across_workers: true }
    job_class { sidekiq_options lock: :until_executed, lock_ttl: ->(_args) { 1 } }
    job_class { sidekiq_options lock: :while_executing, on_conflict: :log, unique_across_queues: false, lock_ttl: 5 }
    job_class { sidekiq_options lock: :until_executing, on_conflict: {client: :log, server: :log} }
    job_class { sidekiq_options queue: "q" }
    warnings = @log.string.lines.map { |line| line[/sidekiq-unique-jobs' (.*)/, 1] }

    assert_equal [
      "an until_expired lock is released when the job succeeds, not when its lock_ttl ends",
      "lock :nope isn't one of sidekiq-unique-jobs' lock types, so no lock is taken",
      "on_conflict :replace isn't followed: a duplicate is dropped",
      "on_conflict #{{"client" => :log, "server" => :reschedule}.inspect} isn't followed: a duplicate is dropped",
      "unique_across_queues isn't followed: jobs are unique by class, queue and arguments",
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
    assert_equal :ran, SidekiqUniqueJobs::Middleware::Server.new.call(1, 2, 3) { :ran }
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

  def test_its_web_file_loads
    load File.expand_path("../lib/sidekiq_unique_jobs/web.rb", __dir__)

    assert_includes @log.string, "sidekiq_unique_jobs/web: Robin's dashboard doesn't show unique job locks"
  end
end
