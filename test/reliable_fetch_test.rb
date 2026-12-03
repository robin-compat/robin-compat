# frozen_string_literal: true

require_relative "test_helper"

class ReliableFetchTest < RobinCompatTest
  cover "Sidekiq::BaseReliableFetch*"

  # As Manyfold sets it up in configure_server, and with
  # gitlab-sidekiq-fetcher's semi-reliable fetch: the fetch stays Robin's.
  def test_setting_up_a_reliable_fetch_keeps_robins
    server = Sidekiq::Config.new(config)

    assert_nil Sidekiq::ReliableFetch.setup_reliable_fetch!(server)
    server[:semi_reliable_fetch] = true

    assert_nil Sidekiq::SemiReliableFetch.setup_reliable_fetch!(server)
    assert_nil server[:fetch_class]
  end

  # Loaded when used, as apps that dropped the gem don't require it, or
  # by the gem's require.
  def test_loaded_when_used_or_required
    assert_operator Sidekiq::SemiReliableFetch, :<, Sidekiq::BaseReliableFetch
    require "sidekiq-reliable-fetch"

    assert_includes $LOADED_FEATURES, File.expand_path("../lib/sidekiq-reliable-fetch.rb", __dir__)
  end

  # Set as config[:fetch_class] directly, they fetch from the capsule's
  # queues, as Sidekiq's own fetch does.
  def test_they_are_basic_fetches
    assert_operator Sidekiq::ReliableFetch, :<, Sidekiq::BasicFetch
    assert_operator Sidekiq::SemiReliableFetch, :<, Sidekiq::BasicFetch
  end
end
