# frozen_string_literal: true

require "sidekiq"

# sidekiq-unique-jobs' interface, so an app's initializer that configures
# it keeps working once the gem (which depends on the real Sidekiq) is
# gone. Its lock options work on Robin's unique jobs: see
# Robin::Compat::UniqueJobs.
module SidekiqUniqueJobs
  class << self
    # The settings robin-compat follows: enabled (false turns locks off, as
    # apps do in tests) and lock_ttl (the time to live of locks without one
    # of their own). Others are kept and ignored.
    def config = Robin::Compat::UniqueJobs.config

    def configure = yield(config)
  end

  # Robin takes the locks itself, so the gem's middleware does nothing.
  module Middleware
    class Client
      def call(*) = yield
    end

    class Server
      def call(*) = yield
    end
  end

  module Server
    def self.configure(_config) = nil
  end
end
