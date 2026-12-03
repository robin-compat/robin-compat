# frozen_string_literal: true

require_relative "test_helper"

module InterruptionsExhaustedTestJobs
  CALLS = []

  class Exhausting
    include Sidekiq::Job
    include Sidekiq::InterruptionsExhausted

    sidekiq_interruptions_exhausted { |job| CALLS << job.fetch("jid") }
  end

  class Unset
    include Sidekiq::Job
    include Sidekiq::InterruptionsExhausted
  end
end

class InterruptionsExhaustedTest < RobinCompatTest
  include InterruptionsExhaustedTestJobs

  cover "Sidekiq::InterruptionsExhausted*"

  def setup
    super
    CALLS.clear
  end

  def handler = Sidekiq::InterruptionsExhausted::HANDLER

  # Its block is called for a job Robin gave up on (a poison pill), as
  # gitlab-sidekiq-fetcher calls it once a job's interruptions run out.
  def test_the_block_is_called_for_a_job_given_up_on
    handler.call({"class" => Exhausting.name, "jid" => "a"}, true)
    handler.call({"class" => Exhausting.name, "jid" => "b"}, false)
    handler.call({"class" => Unset.name, "jid" => "c"}, true)
    handler.call({"class" => "String", "jid" => "d"}, true)

    assert_equal ["a"], CALLS
    assert_nil Unset.interruptions_exhausted_block
  end

  # Including it adds the handler to Robin's recovery handlers, once.
  def test_including_it_adds_the_handler_once
    2.times { Class.new { include Sidekiq::InterruptionsExhausted } }

    assert_equal [handler], config.recovery_handlers
  end

  def test_loaded_when_used
    assert_includes $LOADED_FEATURES, File.expand_path("../lib/sidekiq/interruptions_exhausted.rb", __dir__)
  end
end
