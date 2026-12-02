# frozen_string_literal: true

require "sidekiq_unique_jobs"

# sidekiq-unique-jobs' Web UI tabs (locks and changelogs): Robin's
# dashboard has no page for them, so an app's routes that load this
# keep working without them.
Robin.logger.warn("sidekiq_unique_jobs/web: Robin's dashboard doesn't show unique job locks")
