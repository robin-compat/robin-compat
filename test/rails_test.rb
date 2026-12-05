# frozen_string_literal: true

require_relative "test_helper"
require "rails"
require "active_job/railtie"
require "sidekiq/rails"

class RailsTest < Minitest::Test
  cover "Sidekiq::Rails*"

  def initializer = Sidekiq::Rails.initializers.find { |i| i.name == "sidekiq.active_job" }

  # Runs the initializer, returning the files it required.
  def run_initializer
    required = []
    railtie = Sidekiq::Rails.instance
    railtie.define_singleton_method(:require) { |path| required << path }
    initializer.bind(railtie).run
    required
  ensure
    railtie.singleton_class.remove_method(:require)
  end

  def test_is_a_railtie
    assert_operator Sidekiq::Rails, :<, Rails::Railtie
  end

  def test_loads_the_sidekiq_adapter_before_active_job_picks_one
    assert_equal "active_job.set_configs", initializer.before

    assert_equal ["sidekiq/active_job"], run_initializer
  end

  def test_skips_the_adapter_without_active_job
    railtie = ActiveJob.send(:remove_const, :Railtie)

    assert_empty run_initializer
  ensure
    ActiveJob.const_set(:Railtie, railtie)
  end

  def test_loads_robins_rails_integration
    assert_operator Robin::Rails::Railtie, :<, Rails::Railtie
  end

  def rails_logger(log = StringIO.new, level: Logger::INFO)
    logger = Logger.new(log, level:)
    logger.formatter = ->(severity, _time, progname, message) { "#{severity} #{progname}: #{message}\n" }
    logger
  end

  def test_its_logger_is_a_sidekiq_logger_handing_lines_to_rails
    log = StringIO.new
    logger = Sidekiq::Rails::Logger.new(target = rails_logger(log))

    assert_kind_of Sidekiq::Logger, logger
    assert_same target, logger.target
    assert_true logger.info("one")
    logger.add(Logger::WARN, nil, "app") { "two" }
    logger.add(Logger::ERROR, "three", "app")
    logger.add(nil, "four")
    logger.add(Logger::INFO) { "five" }
    logger << "raw\n"

    assert_equal "INFO : one\nWARN app: two\nERROR app: three\nANY : four\nINFO : five\nraw\n", log.string
    assert_nil logger.datetime_format # a whole ::Logger
  end

  def test_its_logger_keeps_the_rails_loggers_tags
    log = StringIO.new
    target = ActiveSupport::TaggedLogging.new(rails_logger(log))
    logger = Sidekiq::Rails::Logger.new(target)

    target.tagged("req-1") { logger.info("tagged") }

    assert_equal "INFO : [req-1] tagged\n", log.string
  end

  def test_its_logger_has_the_rails_loggers_level_until_it_has_its_own
    log = StringIO.new
    logger = Sidekiq::Rails::Logger.new(target = rails_logger(log))

    assert_equal Logger::INFO, logger.level
    target.level = Logger::WARN

    assert_equal Logger::WARN, logger.level
    assert_true logger.info("dropped")
    logger.level = :error

    assert_equal Logger::ERROR, logger.level
    assert_true logger.warn("dropped")
    logger.log_at(:debug) { assert_equal Logger::DEBUG, logger.level }
    logger.error("kept")

    assert_equal "ERROR : kept\n", log.string
  end

  def stand_in_rails(logger) = Struct.new(:logger).new(logger)

  def test_forward_logger_wraps_the_rails_logger_robin_logs_to
    config = Robin::Config.new
    config.logger = target = rails_logger

    Sidekiq::Rails.forward_logger(config:, rails: stand_in_rails(target))

    assert_instance_of Sidekiq::Rails::Logger, config.logger
    assert_same target, config.logger.target
  end

  def test_forward_logger_leaves_a_logger_of_the_apps_own
    config = Robin::Config.new
    config.logger = own = rails_logger

    Sidekiq::Rails.forward_logger(config:, rails: stand_in_rails(rails_logger))

    assert_same own, config.logger
    Sidekiq::Rails.forward_logger(config:, rails: stand_in_rails(nil))

    assert_same own, config.logger
  end

  # The after_initialize hooks Rails runs once the app has booted, in order.
  def after_initialize_hooks = ActiveSupport.instance_variable_get(:@load_hooks).fetch(:after_initialize).map(&:first)

  def hook_from(path) = after_initialize_hooks.index { |hook| hook.source_location.first.end_with?(path) }

  def test_forwards_robins_logger_once_rails_has_booted
    ours = hook_from("lib/sidekiq/rails.rb")

    assert_operator hook_from("robin/rails/railtie.rb"), :<, ours
    config = Robin.config
    logger = config.logger
    previous = Rails.logger
    Rails.logger = config.logger = target = rails_logger

    after_initialize_hooks.fetch(ours).call(Rails.application)

    assert_instance_of Sidekiq::Rails::Logger, config.logger
    assert_same target, config.logger.target
  ensure
    config.logger = logger
    Rails.logger = previous
  end
end
