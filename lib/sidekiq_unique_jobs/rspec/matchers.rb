# frozen_string_literal: true

require "sidekiq_unique_jobs"

module SidekiqUniqueJobs
  # sidekiq-unique-jobs' RSpec matcher, have_valid_sidekiq_options, which
  # sidekiq_unique_jobs/testing loads, included where RSpec is loaded.
  module RSpec
    module Matchers
      # The on_conflict strategies sidekiq-unique-jobs takes.
      STRATEGIES = %w[log raise reject replace reschedule].freeze

      # Passes where a job class's lock options are valid ones for
      # sidekiq-unique-jobs: a lock type it has, and on_conflict strategies
      # it has (robin-compat logs, as the class loads, those it doesn't
      # follow).
      class HaveValidSidekiqOptions
        def matches?(worker)
          @worker = worker
          options = worker.get_sidekiq_options
          lock = options["lock"]
          conflict = options["on_conflict"]
          @problems = []
          @problems << "lock: #{lock.inspect} isn't a lock type" unless Robin::Compat::UniqueJobs.lock_type?(lock)
          (Array(conflict.instance_of?(Hash) ? conflict.values : conflict).map(&:to_s) - STRATEGIES).each do |strategy|
            @problems << "on_conflict: #{strategy} isn't a strategy"
          end
          @problems.empty?
        end

        def failure_message = "Expected #{@worker} to have valid sidekiq options but found the following problems:\n#{@problems.join("\n")}\n"

        def description = "have valid sidekiq options"
      end

      def have_valid_sidekiq_options(*) = HaveValidSidekiqOptions.new

      # Includes the matcher in +rspec+'s examples, where it's RSpec (nil
      # where RSpec isn't loaded).
      def self.include_in(rspec) = rspec&.configure { |config| config.include(self) }
    end
  end
end

SidekiqUniqueJobs::RSpec::Matchers.include_in((defined?(::RSpec.configure) && ::RSpec) || nil)
