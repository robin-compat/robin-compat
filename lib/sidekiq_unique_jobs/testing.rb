# frozen_string_literal: true

# sidekiq-unique-jobs' testing file, which apps' spec helpers require:
# Sidekiq's fake mode, as it turns on, and its RSpec matcher.
require "sidekiq_unique_jobs"
require "sidekiq/testing"
require "sidekiq_unique_jobs/rspec/matchers"
