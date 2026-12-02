# frozen_string_literal: true

require "sidekiq"
require "i18n"

# Sidekiq's middleware to run each job in the locale it was pushed in:
#
#   require "sidekiq/middleware/i18n" # in an initializer
#
# A pushed job keeps I18n.locale as its "locale" (unless it has one), and
# runs inside I18n.with_locale of it (or of I18n.default_locale, for a job
# without one).
module Sidekiq
  module Middleware
    module I18n
      # Saves the current locale into each job pushed.
      class Client
        include Sidekiq::ClientMiddleware
        include Robin::Middleware::Stateless

        def call(_job_class, job, _queue, _redis)
          job["locale"] ||= ::I18n.locale
          yield
        end
      end

      # Runs each job in its locale.
      class Server
        include Sidekiq::ServerMiddleware
        include Robin::Middleware::Stateless

        def call(_job, job, _queue, &) = ::I18n.with_locale(job.fetch("locale", ::I18n.default_locale), &)
      end
    end
  end

  configure_client do |config|
    config.client_middleware { |chain| chain.add(Middleware::I18n::Client) }
  end

  configure_server do |config|
    config.client_middleware { |chain| chain.add(Middleware::I18n::Client) }
    config.server_middleware { |chain| chain.add(Middleware::I18n::Server) }
  end
end
