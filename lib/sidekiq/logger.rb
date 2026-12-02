# frozen_string_literal: true

module Sidekiq
  # Sidekiq's job logging context: Context.with(key: value) { ... } adds
  # to every line logged inside the block; Context.add, to the rest of the
  # running job's.
  module Context
    def self.with(hash, &) = Robin::Context.with(hash, &)

    def self.current = Robin::Context.current

    def self.add(key, value)
      current[key] = value
    end
  end

  # Sidekiq's logger: a ::Logger, as apps make one
  # (config.logger = Sidekiq::Logger.new($stdout)), with Robin's log
  # formatters under Sidekiq's names.
  class Logger < ::Logger
    module Formatters
      # What an app's own formatter subclasses, as Sidekiq's do: the
      # thread's id (Robin's, so its lines and Robin's agree), the job's
      # logging context (Sidekiq 6.5 and 7's ctx), formatted as Sidekiq 8
      # formats it, and Sidekiq 8's colors for each level.
      class Base < ::Logger::Formatter
        COLORS = {
          "DEBUG" => "\e[1;32mDEBUG\e[0m", # green
          "INFO" => "\e[1;34mINFO \e[0m", # blue
          "WARN" => "\e[1;33mWARN \e[0m", # yellow
          "ERROR" => "\e[1;31mERROR\e[0m", # red
          "FATAL" => "\e[1;35mFATAL\e[0m" # pink
        }.freeze

        def tid = Robin::JobLogger.tid

        def ctx = Context.current

        # " key=value ..." for the context ("" when it's empty), Arrays
        # joined with commas.
        def format_context(context = ctx)
          context.map { |key, value| " #{key}=#{value.is_a?(Array) ? value.join(",") : value}" }.join
        end
      end

      Pretty = Robin::JobLogger::Formatter
      Plain = Robin::JobLogger::Formatter
      JSON = Robin::JobLogger::JSONFormatter
      WithoutTimestamp = Robin::JobLogger::Formatter
    end

    # Sidekiq 7's: logs at +level+ in this thread for the block.
    def log_at(level, &) = with_level(level, &)
  end
end
