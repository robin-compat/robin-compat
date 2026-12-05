# frozen_string_literal: true

require "sidekiq_unique_jobs"
# As sidekiq-unique-jobs' does, so an app that requires only this file
# can mount Sidekiq::Web.
require "sidekiq/web"

# sidekiq-unique-jobs' Web UI tabs (locks and changelogs): Robin's
# dashboard has no page for them, so an app's routes that load this
# keep working without them.
Robin.logger.warn("sidekiq_unique_jobs/web: Robin's dashboard doesn't show unique job locks")
