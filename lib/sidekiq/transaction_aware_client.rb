# frozen_string_literal: true

require "sidekiq/client"
require "robin/rails/transactional_push"

module Sidekiq
  # Sidekiq's client that holds a job pushed inside an Active Record
  # transaction until the transaction commits, as a job's
  # sidekiq_options client_class: names it, on Robin's transactional push
  # (Robin::Rails::TransactionalPush, which needs Rails 7.2: before it,
  # the job is pushed right away). The jid is there at once, so the app
  # can save it in the same transaction. A job in a batch, and a bulk
  # push, go right away, as in Sidekiq.
  class TransactionAwareClient < Client
    # mutant:disable -- Batch is Sidekiq::Batch once sidekiq-pro is
    # loaded, which reads the same batch
    def push(item)
      return super if Robin::Batch.current

      item = item.transform_keys(&:to_s)
      item["jid"] ||= Robin.generate_jid
      return super unless Robin::Rails::TransactionalPush.call([item]) { super(item) }

      item.fetch("jid")
    end
  end
end
