# frozen_string_literal: true

require_relative "test_helper"

class ExtensionsTest < RobinCompatTest
  cover "Sidekiq::Extensions*"

  def setup
    super
    @log = StringIO.new
    config.logger = Logger.new(@log)
  end

  # Panoptes enables them as it boots, and never calls .delay.
  def test_enabling_the_delay_extensions_warns
    Sidekiq::Extensions.enable_delay!

    assert_match(/WARN.*Sidekiq::Extensions.enable_delay! does nothing on robin-compat: Sidekiq 6's .delay isn't provided; push jobs with perform_async/, @log.string)
    refute_respond_to Object, :delay
  end
end
