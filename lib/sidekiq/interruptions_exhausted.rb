# frozen_string_literal: true

require "sidekiq"

module Sidekiq
  # gitlab-sidekiq-fetcher's sidekiq_interruptions_exhausted: a job class's
  # block for a job that was running each time its process died, until
  # Robin gave up on it (config.max_recoveries) and moved it to the dead
  # set. It's called with the job.
  #
  #   include Sidekiq::InterruptionsExhausted
  #
  #   sidekiq_interruptions_exhausted { |job| ... }
  module InterruptionsExhausted
    # Robin's recovery handler that calls the block.
    HANDLER = lambda do |payload, poison|
      klass = poison && Object.const_get(payload.fetch("class"))
      klass.interruptions_exhausted_block&.call(payload) if klass.respond_to?(:interruptions_exhausted_block)
    end

    def self.included(base)
      base.extend(ClassMethods)
      handlers = Robin.config.recovery_handlers
      handlers << HANDLER unless handlers.include?(HANDLER)
    end

    module ClassMethods
      def sidekiq_interruptions_exhausted(&block)
        @interruptions_exhausted_block = block
      end

      attr_reader :interruptions_exhausted_block
    end
  end
end
