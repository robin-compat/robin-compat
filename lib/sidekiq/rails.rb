# frozen_string_literal: true

# Robin's Rails integration does the rest of the Rails wiring; loaded now,
# so its Railtie joins the app's boot even if robin was loaded first.
require "robin/rails"

module Sidekiq
  # Sets up Active Job's :sidekiq adapter name and sidekiq_options on
  # Active Job classes.
  class Rails < ::Rails::Railtie
    # Sidekiq.logger outside Robin's server, where Robin logs to
    # Rails.logger: a Sidekiq::Logger, as on Sidekiq (apps' tests expect
    # one, and Sorbet signatures want a ::Logger, which Rails 7.1's
    # BroadcastLogger isn't), that hands each line to Rails.logger, so
    # lines still go where Rails sends them, with its tags. Its level is
    # Rails.logger's until the app sets its own.
    class Logger < Sidekiq::Logger
      attr_reader :target

      def initialize(target)
        super(nil)
        @target = target
        @level = nil
      end

      def level = super || target.level

      def add(severity, message = nil, progname = nil, &)
        return true if (severity || UNKNOWN) < level

        target.add(severity, message, progname, &)
      end

      def <<(message)
        target << message
      end
    end

    # Before Active Job looks up the configured adapter. Loaded right away
    # (without loading ActiveJob::Base), so a server can run jobs naming
    # Sidekiq's wrapper classes before anything loads Active Job.
    initializer "sidekiq.active_job", before: "active_job.set_configs" do
      require "sidekiq/active_job" if defined?(::ActiveJob::Railtie)
    end

    # After Robin's own after_initialize (robin/rails, required above,
    # registers it first), which points Robin at Rails.logger.
    config.after_initialize { Rails.forward_logger }

    # Wraps Rails.logger in a Sidekiq::Rails::Logger where Robin logs to
    # it. A logger of the app's own is left as it is.
    def self.forward_logger(config: Robin.config, rails: ::Rails)
      target = rails.logger
      config.logger = Logger.new(target) if config.logger.equal?(target)
    end
  end
end
