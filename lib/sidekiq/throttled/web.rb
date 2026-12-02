# frozen_string_literal: true

require "sidekiq/throttled"

# sidekiq-throttled's Web UI tab: Robin's dashboard shows each throttled
# job's limits on its Limiters page instead.
Robin.logger.warn("sidekiq/throttled/web: Robin's dashboard shows throttling on its Limiters page")
