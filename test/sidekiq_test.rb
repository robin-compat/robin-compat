# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"

class SidekiqTestComplexArgsJob
  include Sidekiq::Job

  def perform(*) = nil
end

class SidekiqModuleTest < RobinCompatTest
  cover "Sidekiq."

  # Files that loaded register blocks (sidekiq/throttled.rb's and
  # sidekiq/limit_fetch.rb's), so each test starts without them.
  def setup
    super
    Sidekiq.server_blocks.clear
  end

  def teardown
    Sidekiq.server_blocks.clear
    Robin.instance_variable_set(:@server, false)
    super
  end

  def test_constants
    assert_equal "8.1.0", Sidekiq::VERSION
    assert_equal 8, Sidekiq::MAJOR
    assert_equal "Sidekiq", Sidekiq::NAME
    assert_same Robin::Shutdown, Sidekiq::Shutdown
    assert_true Sidekiq.pro?
    assert_true Sidekiq.ent?
  end

  def test_defaults_give_robin_sidekiqs_layout_and_retries
    c = Robin::Config.new

    assert_same c, Sidekiq.defaults!(c)
    assert_equal ["", "robin:", 25, Sidekiq::Job::RETRY_BACKOFF], [c.key_prefix, c.internal_key_prefix, c.max_retries, c.retry_backoff]
    assert_equal "queue:default", c.key("queue", "default")
    assert_equal "robin:inflight:x", c.key("inflight", "x")
    custom = Robin::Config.new
    backoff = ->(*) { 1 }
    custom.key_prefix = "app:"
    custom.max_retries = 3
    custom.retry_backoff = backoff
    Sidekiq.defaults!(custom)

    assert_equal ["app:", "app:", 3, backoff], [custom.key_prefix, custom.internal_key_prefix, custom.max_retries, custom.retry_backoff]
  end

  def test_configure_server_and_client
    seen = []
    Sidekiq.configure_client { |c| seen << [:client, c] }
    Sidekiq.configure_server { |c| seen << [:server, c] }

    assert_equal [[:client, Sidekiq.default_configuration]], seen
    assert_instance_of Sidekiq::Config, Sidekiq.default_configuration
    assert_same config, Sidekiq.default_configuration.robin
    assert_same Sidekiq.default_configuration, Sidekiq.default_configuration
    Robin.server!
    Sidekiq.configure_server { |c| seen << [:server2, c] }
    Sidekiq.configure_client { |c| seen << [:client2, c] }

    assert_equal %i[client server2], seen.map(&:first)
    assert_same Sidekiq.default_configuration, seen.last.last
    assert_equal 2, Sidekiq.server_blocks.size
    assert_true Sidekiq.server?
  end

  def test_configure_embed_runs_the_server_blocks
    seen = []
    Sidekiq.configure_server { |c| seen << [:server, c.concurrency] }
    embedded = Sidekiq.configure_embed do |c|
      seen << [:embed, c.class]
      c.queues = %w[a]
    end

    assert_equal [[:server, 2], [:embed, Sidekiq::Config]], seen
    assert_instance_of Robin::Embedded, embedded
    assert_equal %w[a], config.queues
    assert_instance_of Robin::Embedded, Sidekiq.configure_embed
  end

  def test_redis_logger_and_json
    assert_equal "PONG", Sidekiq.redis(&:ping)
    assert_instance_of Sidekiq::RedisConnection::Pool, Sidekiq.redis_pool
    assert Sidekiq.redis_info.key?("redis_version")
    assert_same Robin.logger, Sidekiq.logger
    logger = Logger.new(nil)
    Sidekiq.logger = logger

    assert_same logger, config.logger
    assert_equal '{"a":1}', Sidekiq.dump_json({"a" => 1})
    assert_equal({"a" => 1}, Sidekiq.load_json('{"a":1}'))
  end

  def test_strict_args_and_job_options
    Sidekiq.strict_args!

    assert_equal :raise, config.strict_args
    Sidekiq.strict_args!(:warn)

    assert_equal :warn, config.strict_args
    assert_same Sidekiq::Job.default_options, Sidekiq.default_job_options
  end

  def test_transactional_push_uses_robin_rails
    paths = recording_requires(Sidekiq) { Sidekiq.transactional_push! }

    assert_equal ["robin/rails/transactional_push"], paths

    assert_same Robin::Rails::TransactionalPush, config.push_deferrer
  end

  # robin-compat is released apart from robin, for the robin versions its
  # gemspec names: the robin running is one of them.
  def test_runs_on_a_robin_it_allows
    requirement = Gem::Requirement.new(*Robin::Compat::ROBIN_REQUIREMENT)

    assert_operator requirement, :satisfied_by?, Gem::Version.new(Robin::VERSION)
    assert_equal requirement, Gem::Specification.load(File.expand_path("../robin-compat.gemspec", __dir__)).dependencies.find { |d| d.name == "robin" }.requirement
  end

  # Bundler.require loads robin-compat.rb, as it loaded sidekiq-pro and
  # sidekiq-ent when they were in the Gemfile: their interfaces are there
  # without requiring them.
  def test_requiring_robin_compat_loads_pro_and_enterprise
    code = 'require "robin-compat"; print [Sidekiq::Client.respond_to?(:reliable_push!), defined?(Sidekiq::Batch), defined?(Sidekiq::Limiter), defined?(Sidekiq::Periodic), defined?(SidekiqUniqueJobs)].inspect'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal '[true, "constant", "constant", "constant", "constant"]', out
  end

  # Its API loads when it's used, as apps use it without requiring
  # sidekiq/api (Dawarich's user deletion scans Sidekiq::ScheduledSet).
  def test_the_api_loads_when_its_used
    code = <<~RUBY
      require "sidekiq"
      loaded = -> { $LOADED_FEATURES.any? { |f| f.end_with?("/sidekiq/api.rb") } }
      before = loaded.call
      print [before, Sidekiq::ScheduledSet.superclass.name, loaded.call, Sidekiq::API.all? { |name| Sidekiq.const_defined?(name, false) && !Sidekiq.autoload?(name) }].inspect
    RUBY
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal '[false, "Sidekiq::JobSet", true, true]', out
    api = File.read(File.expand_path("../lib/sidekiq/api.rb", __dir__))

    assert_equal api.scan(/^  (?:class|module) ([A-Z]\w*)|^  ([A-Z]\w*) = /).map { |pair| pair.compact.first.to_sym }.sort, Sidekiq::API.sort, "every constant sidekiq/api.rb defines"
  end

  def test_rails_integration_loads_with_rails
    require "rails"

    assert_equal ["sidekiq/rails"], recording_requires(Sidekiq) { Sidekiq.integrate_rails }
    assert defined?(Sidekiq::Rails)
    engine = ::Rails.send(:remove_const, :Engine)

    assert_empty recording_requires(Sidekiq) { assert_nil Sidekiq.integrate_rails }
  ensure
    ::Rails.const_set(:Engine, engine) if engine
  end

  def test_unknown_testing_modes
    error = assert_raises(RuntimeError) { Sidekiq.testing!(:sideways) }

    assert_equal "Unknown testing mode: sideways", error.message
  end

  def test_defaults_track_worker_threads_capsules_once
    Sidekiq.defaults!(config)
    Sidekiq.defaults!(config)

    assert_equal [Sidekiq::CAPSULE_TRACKER], config.event_handlers
    assert_equal 1, config.server_middleware.count { |entry| entry.klass == Robin::Compat::UniqueJobs::RuntimeLock }
    assert_true config.server_middleware.exists?(Robin::Compat::UniqueJobs::RuntimeLock)
  end

  # Robin's default logger becomes a Sidekiq::Logger, as Sidekiq's default
  # is one, with its level and formatter. An app's own is kept.
  def test_defaults_make_robins_logger_a_sidekiq_logger
    fresh = Robin::Config.new
    robins = fresh.logger
    robins.level = ::Logger::WARN
    Sidekiq.defaults!(fresh)

    assert_instance_of Sidekiq::Logger, fresh.logger
    assert_equal ::Logger::WARN, fresh.logger.level
    assert_same robins.formatter, fresh.logger.formatter
    assert_same $stdout, fresh.logger.instance_variable_get(:@logdev).dev
    [::Logger.new(nil), ::Logger.new(nil, formatter: Robin::JobLogger::JSONFormatter.new),
      Class.new(::Logger).new(nil, formatter: Robin::JobLogger::Formatter.new)].each do |own|
      mine = Robin::Config.new
      mine.logger = own
      Sidekiq.defaults!(mine)

      assert_same own, mine.logger
    end
  end

  # What defaults! adds goes on the config it's given, not Sidekiq's own.
  def test_defaults_change_only_the_config_given
    other = Robin::Config.new
    Sidekiq.defaults!(other)

    assert_true other.server_middleware.exists?(Robin::Compat::UniqueJobs::RuntimeLock)
    assert_equal [Sidekiq::CRON_START, Sidekiq::SCHEDULER_START], other.lifecycle.fetch(:startup) & [Sidekiq::CRON_START, Sidekiq::SCHEDULER_START]
    config.server_middleware.remove(Robin::Compat::UniqueJobs::RuntimeLock)
    config.lifecycle.fetch(:startup).clear
    Sidekiq.defaults!(Robin::Config.new)

    assert_false config.server_middleware.exists?(Robin::Compat::UniqueJobs::RuntimeLock)
    assert_empty config.lifecycle.fetch(:startup)
  end

  def test_defaults_leave_robins_batch_status_without_sidekiq_batch
    require "sidekiq/batch"
    batch = Sidekiq.send(:remove_const, :Batch)

    assert_same Robin::Batch::Status, Sidekiq.defaults!(Robin::Config.new).batch_status_class
  ensure
    Sidekiq.const_set(:Batch, batch) if batch
  end

  def test_defaults_give_batch_callbacks_sidekiqs_status
    require "sidekiq/batch"
    c = Sidekiq.defaults!(Robin::Config.new)

    assert_same Sidekiq::Batch::Status, c.batch_status_class
    other = Class.new(Robin::Batch::Status)
    c.batch_status_class = other

    assert_same other, Sidekiq.defaults!(c).batch_status_class
  end

  def test_testing_switch
    assert_equal ["sidekiq/testing"], recording_requires(Sidekiq) { Sidekiq.testing! }
    assert_predicate Sidekiq::Testing, :fake?
    Sidekiq.testing!("disable")

    assert_predicate Sidekiq::Testing, :disabled?
    Sidekiq.testing!(:fake)

    assert_predicate Sidekiq::Testing, :fake?
    Sidekiq.testing!(:inline) { assert_predicate Sidekiq::Testing, :inline? }

    assert_predicate Sidekiq::Testing, :fake?
    Sidekiq.testing!(:disable)

    assert_predicate Sidekiq::Testing, :disabled?
  ensure
    Sidekiq::Testing.disable!
    Robin::Client.interceptor = nil
  end

  def test_freeze_and_loader
    assert_same Sidekiq.default_configuration, Sidekiq.freeze!
    assert_nil Sidekiq.loader
  end

  # Sidekiq 6.5's settings on the module, as configure_server's.
  def test_sidekiq_6_5s_configuration_on_the_module
    sidekiq = Sidekiq.default_configuration
    Sidekiq[:concurrency] = 7
    Sidekiq.options = {timeout: 9}

    assert_same sidekiq, Sidekiq.options
    assert_equal [7, 9, 9, :none, nil], [Sidekiq[:concurrency], sidekiq[:timeout], Sidekiq.fetch(:timeout), Sidekiq.fetch(:nope, :none), Sidekiq[:nope]]
    assert_same sidekiq, Sidekiq.merge!(custom: 1)
    assert_equal 1, sidekiq[:custom]
    Sidekiq.concurrency = 3
    Sidekiq.queues = %w[a b]
    Sidekiq.average_scheduled_poll_interval = 4

    assert_equal [3, %w[a b], 4], [config.concurrency, config.queues, config.poll_interval]
    Sidekiq.redis = {url: REDIS_URL, size: 4}

    assert_equal 4, config.redis_options[:pool_size]
  end

  def test_sidekiq_6_5s_middleware_and_handlers_on_the_module
    a = Class.new { def call(*) = yield }
    Sidekiq.server_middleware { |chain| chain.add(a) }
    Sidekiq.client_middleware { |chain| chain.add(a) }

    assert_includes config.server_middleware.map(&:klass), a
    assert_includes config.client_middleware.map(&:klass), a
    assert_instance_of Sidekiq::Middleware::Chain, Sidekiq.server_middleware
    handler = ->(_error, _context) {}
    Sidekiq.error_handlers << handler
    Sidekiq.death_handlers << handler

    assert_equal [handler, handler], [config.error_handlers.last, config.death_handlers.last]
    seen = []
    Sidekiq.error_handlers << ->(error, context) { seen << [error.message, context[:at]] }
    Sidekiq.handle_exception(RuntimeError.new("x"), at: 1)
    Sidekiq.handle_exception(RuntimeError.new("y"))

    assert_equal [["x", 1], ["y", nil]], seen
    # (On a configuration of its own: the test's runs sidekiq-cron's.)
    sidekiq = Sidekiq.instance_variable_set(:@config, Sidekiq::Config.new(Robin::Config.new))
    fired = []
    Sidekiq.on(:startup) { fired << :startup }
    sidekiq.robin.fire_event(:startup)

    assert_equal [:startup], fired
  end

  def test_sidekiq_6_5s_job_options_and_log_formatter_on_the_module
    Sidekiq.default_worker_options = {"retry" => 3}

    assert_equal 3, Sidekiq.default_worker_options["retry"]
    assert_same Sidekiq.default_job_options, Sidekiq.default_worker_options
    formatter = Sidekiq::Logger::Formatters::JSON.new
    Sidekiq.log_formatter = formatter

    assert_same formatter, Sidekiq.log_formatter
    assert_same formatter, config.logger.formatter
  ensure
    Sidekiq.default_job_options = {"retry" => true, "queue" => "default"}
  end

  def test_compatible_with_sidekiq_6_5
    Sidekiq.compatible_with = "6.5"

    assert_equal "6.5", Sidekiq.compatible_with
    assert_true Sidekiq.compatible_before?("7.0")
    assert_equal :seconds, config.job_timestamps
    assert_equal :warn, config.strict_args
  end

  # Sidekiq 6.5 warns about arguments that aren't JSON-native, and pushes
  # the job (Panoptes passes a Time). Sidekiq 7 raises.
  def test_compatible_with_sidekiq_6_5_warns_about_complex_arguments
    Sidekiq.compatible_with = "6.5"
    log = StringIO.new
    config.logger = Logger.new(log)

    assert_kind_of String, SidekiqTestComplexArgsJob.perform_async(Time.at(0).utc)

    assert_includes log.string, "must be JSON-native types"
    Sidekiq.strict_args!

    assert_equal :raise, config.strict_args
    Sidekiq.compatible_with = "7.0"

    assert_equal :raise, config.strict_args
  end

  def test_compatible_with
    assert_equal "8.1", Sidekiq.compatible_with
    assert_false Sidekiq.compatible_before?("8.0")
    assert_equal :milliseconds, config.job_timestamps

    Sidekiq.compatible_with = "7.2.4"

    assert_equal "7.2.4", Sidekiq.compatible_with
    assert_true Sidekiq.compatible_before?("7.3")
    assert_false Sidekiq.compatible_before?("7.2")
    refute Sidekiq.compatible_before?("7.2.4")
    assert_equal :seconds, config.job_timestamps
    Sidekiq.compatible_with = 8.0

    assert_equal "8.0", Sidekiq.compatible_with
    refute Sidekiq.compatible_before?("8.0")
    assert_equal :milliseconds, config.job_timestamps
    Sidekiq.compatible_with = "8.1.7"
    Sidekiq.compatible_with = "7"

    assert_equal "7", Sidekiq.compatible_with
    ["6.4.2", "8.2", "9", "", nil, "seven"].each do |version|
      error = assert_raises(ArgumentError) { Sidekiq.compatible_with = version }

      assert_equal "robin-compat follows Sidekiq 6.5 to 8.1, not #{version.inspect}", error.message
    end
    assert_equal "7", Sidekiq.compatible_with
  end

  def test_defaults_record_times_in_seconds_for_sidekiq_7
    fresh = Robin::Config.new
    Sidekiq.defaults!(fresh)

    assert_equal :milliseconds, fresh.job_timestamps
    Sidekiq.compatible_with = "7.0"
    Sidekiq.defaults!(fresh = Robin::Config.new)

    assert_equal :seconds, fresh.job_timestamps
    assert_equal :raise, fresh.strict_args
    Sidekiq.compatible_with = "6.5"
    Sidekiq.defaults!(fresh = Robin::Config.new)

    assert_equal :warn, fresh.strict_args
  end

  # Sidekiq::Scheduled and SidekiqUniqueJobs load when they're used, as
  # GitLab's initializer prepends to Sidekiq::Scheduled::Poller.
  def test_scheduled_loads_when_its_used
    code = 'require "sidekiq"; p Sidekiq.autoload?(:Scheduled); p Sidekiq::Scheduled::Poller.name; ' \
      "p Object.autoload?(:SidekiqUniqueJobs); p SidekiqUniqueJobs::Conflict.name"
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal "\"sidekiq/scheduled\"\n\"Sidekiq::Scheduled::Poller\"\n\"sidekiq_unique_jobs\"\n\"SidekiqUniqueJobs::Conflict\"\n", out
  end

  # sidekiq/version.rb and sidekiq/cron/version.rb load on their own, as
  # gems and GitLab's patches require them.
  def test_version_files
    code = 'require "sidekiq/version"; require "sidekiq/cron/version"; p [Sidekiq::VERSION, Sidekiq::MAJOR, Sidekiq.gem_version.to_s, Sidekiq::Cron::VERSION, defined?(Sidekiq::Job)]'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal %(["8.1.0", 8, "8.1.0", "2.4.0", nil]\n), out
    assert_instance_of Gem::Version, Sidekiq.gem_version
    assert_equal Gem::Version.new(Sidekiq::VERSION), Sidekiq.gem_version
  end

  # sidekiq/job_retry loads on its own, before Sidekiq or Robin, as
  # GitLab's sidekiq-cluster requires it (with Robin's module opened by
  # robin-compat's version file, as Bundler loads the gemspec).
  def test_job_retry_loads_on_its_own
    code = 'require "robin/compat/version"; require "sidekiq/job_retry"; p Sidekiq::JobRetry::Skip.superclass'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal "Sidekiq::JobRetry::Handled\n", out
  end
end
