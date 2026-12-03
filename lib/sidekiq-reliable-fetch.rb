# frozen_string_literal: true

# gitlab-sidekiq-fetcher's interface. Robin's fetch is always reliable:
# jobs a crashed process was running go back to their queues.
require "sidekiq/reliable_fetch"
