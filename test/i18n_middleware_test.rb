# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "sidekiq/middleware/i18n"

# What servers run as they start (kept here, as other tests clear the
# list).
I18N_SERVER_BLOCK = Sidekiq.server_blocks.find { |block| block.source_location.first.end_with?("lib/sidekiq/middleware/i18n.rb") }

class I18nMiddlewareTest < RobinCompatTest
  cover "Sidekiq::Middleware::I18n*"

  Client = Sidekiq::Middleware::I18n::Client
  Server = Sidekiq::Middleware::I18n::Server

  def setup
    super
    @available = I18n.available_locales
    I18n.available_locales = %i[en de fr]
    I18n.default_locale = :en
  end

  def teardown
    I18n.locale = I18n.default_locale
    I18n.available_locales = @available
    super
  end

  def test_a_pushed_job_keeps_the_current_locale
    job = {"class" => "J", "args" => []}

    I18n.with_locale(:de) { assert_equal :pushed, Client.new.call("J", job, "default", nil) { :pushed } }

    assert_equal :de, job.fetch("locale")
    own = {"class" => "J", "args" => [], "locale" => "fr"}
    I18n.with_locale(:de) { Client.new.call("J", own, "default", nil) { nil } }

    assert_equal "fr", own.fetch("locale")
  end

  def test_a_job_runs_in_its_locale
    seen = Server.new.call(nil, {"locale" => "de"}, "default") { I18n.locale }

    assert_equal [:de, :en], [seen, I18n.locale]
    I18n.with_locale(:fr) do
      assert_equal :en, Server.new.call(nil, {}, "default") { I18n.locale }, "the default locale, without one"
    end
  end

  # As Sidekiq's file does: a client saves the locale, and a server saves
  # it too (jobs push jobs) and runs each job in it.
  def test_loading_it_adds_the_middleware
    code = 'require "sidekiq"; require "sidekiq/middleware/i18n"; print Robin.config.client_middleware.map(&:klass).last'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)

    assert_predicate status, :success?, out
    assert_equal "Sidekiq::Middleware::I18n::Client", out
    server = Sidekiq::Config.new(Robin::Config.new)
    I18N_SERVER_BLOCK.call(server)

    assert_equal [Client, Server], [server.robin.client_middleware.map(&:klass).last, server.robin.server_middleware.map(&:klass).last]
  end

  # Through a push and a run, as an app's jobs go.
  def test_jobs_run_in_the_locale_they_were_pushed_in
    config.client_middleware { |chain| chain.add(Client) }
    config.server_middleware { |chain| chain.add(Server) }
    payload = {"class" => "J", "args" => [], "jid" => "j1", "queue" => "default"}
    I18n.with_locale(:fr) { config.client_middleware.invoke("J", payload, "default", nil) { payload } }
    payload = JSON.parse(JSON.generate(payload))

    assert_equal "fr", payload.fetch("locale")
    assert_equal :fr, config.server_middleware.invoke(Object.new, payload, "default") { I18n.locale }
  end
end
