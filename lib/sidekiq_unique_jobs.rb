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

    # Where it logs: Sidekiq's logger, as the gem's is by default.
    def logger = Sidekiq.logger

    # The callbacks for lock events (on.duplicate, on.lock_failed and the
    # rest), which an app's initializer sets. They're kept, so it runs,
    # but Robin's unique jobs don't call them, which is logged.
    def reflect
      yield reflections
      logger.warn("sidekiq-unique-jobs' reflections (SidekiqUniqueJobs.reflect) aren't called on Robin")
    end

    def reflections = @reflections ||= Reflections.new
  end

  # The callbacks SidekiqUniqueJobs.reflect was given, by event.
  class Reflections
    attr_reader :handlers

    def initialize
      @handlers = {}
    end

    def method_missing(name, *args, &block)
      (block && args.empty?) ? @handlers[name] = block : super
    end

    def respond_to_missing?(*) = true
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
    def self.configure(_config)
    end
  end
end
