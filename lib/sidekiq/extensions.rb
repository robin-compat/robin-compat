# frozen_string_literal: true

require "sidekiq"

module Sidekiq
  # Sidekiq 6's delay extensions (.delay on any class, mailer or model),
  # which Sidekiq 7 removed. robin-compat doesn't provide them: enabling
  # them warns, and .delay stays undefined, so a call to it fails where
  # it's made. Apps that only enable them (Panoptes) boot as they did.
  module Extensions
    def self.enable_delay!
      Robin.logger.warn("Sidekiq::Extensions.enable_delay! does nothing on robin-compat: Sidekiq 6's .delay isn't provided; push jobs with perform_async")
    end
  end
end
