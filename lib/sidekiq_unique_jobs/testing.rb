# frozen_string_literal: true

# sidekiq-unique-jobs' testing file, which apps' test helpers require:
# Sidekiq's fake mode, as it turns on, its RSpec matcher, and clearing
# jobs releasing their locks.
require "sidekiq_unique_jobs"
require "sidekiq/testing"
require "sidekiq_unique_jobs/rspec/matchers"

Sidekiq::Job::TestingMethods.prepend(SidekiqUniqueJobs::Testing::Clear)
Sidekiq::Job.singleton_class.prepend(SidekiqUniqueJobs::Testing::ClearAll)
