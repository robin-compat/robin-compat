# frozen_string_literal: true

require "sidekiq/fetch"

module Sidekiq
  # gitlab-sidekiq-fetcher's fetches, which apps set up in
  # configure_server. Robin's own fetch is always reliable, so setting
  # one up changes nothing.
  class BaseReliableFetch < BasicFetch
    def self.setup_reliable_fetch!(config)
    end
  end

  class ReliableFetch < BaseReliableFetch
  end

  class SemiReliableFetch < BaseReliableFetch
  end
end
