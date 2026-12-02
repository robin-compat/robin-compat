# frozen_string_literal: true

require_relative "test_helper"
require "sidekiq-pro"

# Sidekiq::TransactionAwareClient, and a job class's client_class.
class TransactionAwareClientTest < RobinCompatTest
  cover "Sidekiq::TransactionAwareClient*"
  cover "Sidekiq::Job*"

  class Plain
    include Sidekiq::Job

    def perform(*) = nil
  end

  class AfterCommit
    include Sidekiq::Job

    sidekiq_options queue: "tx", client_class: Sidekiq::TransactionAwareClient

    def perform(*) = nil
  end

  class Inheriting < AfterCommit; end

  # A client that records the jobs it was asked to push.
  class Recording < Sidekiq::Client
    PUSHED = []

    def push(item) = PUSHED << item
  end

  def queued(queue) = redis("LRANGE", key("queue:#{queue}"), 0, -1).map { |raw| JSON.parse(raw) }

  # Runs the block with Robin's transactional push holding each delivery
  # (as inside a transaction), returning them.
  def holding
    held = []
    deferrer = ->(payloads, &deliver) { held << [payloads, deliver] && true }
    original = Robin::Rails::TransactionalPush.method(:call)
    Robin::Rails::TransactionalPush.define_singleton_method(:call, &deferrer)
    yield held
  ensure
    Robin::Rails::TransactionalPush.singleton_class.send(:remove_method, :call)
    Robin::Rails::TransactionalPush.define_singleton_method(:call, original)
  end

  def test_require_sidekiq_loads_it
    assert_operator Sidekiq::TransactionAwareClient, :<, Sidekiq::Client
  end

  # Inside a transaction, the job waits for the commit: its jid is there
  # at once, and it's pushed with that jid when the transaction commits.
  def test_a_job_waits_for_the_transaction_to_commit
    holding do |held|
      jid = AfterCommit.perform_async(1)

      assert_match(/\A\h{24}\z/, jid)
      assert_empty queued("tx")
      assert_equal [[jid, [1]]], held.flat_map { |payloads, _| payloads.map { |p| p.values_at("jid", "args") } }
      held.each { |_, deliver| deliver.call }

      assert_equal [[jid, [1]]], queued("tx").map { |job| job.values_at("jid", "args") }
      refute queued("tx").first.key?("client_class"), "not in the job"
    end
    holding do |held|
      symbols = Sidekiq::TransactionAwareClient.new.push(class: Plain, args: [8], queue: "tx")
      held.each { |_, deliver| deliver.call }

      assert_equal symbols, queued("tx").first.fetch("jid"), "Symbol keys"
    end
    given = Sidekiq::TransactionAwareClient.new.push("class" => Plain, "args" => [2], "jid" => "a" * 24, "queue" => "tx")

    assert_equal "a" * 24, given
    assert_equal "a" * 24, queued("tx").first.fetch("jid"), "the newest job, at the queue's head"
  end

  # Outside Rails 7.2's transactions (Robin's transactional push declines),
  # it's pushed at once.
  def test_without_transactions_its_pushed_at_once
    jid = AfterCommit.perform_async(3)

    assert_equal [jid], queued("tx").map { |job| job.fetch("jid") }
  end

  # In a batch, the job goes with the batch's, as in Sidekiq.
  def test_in_a_batch_it_goes_with_the_batch
    holding do |held|
      bid = Sidekiq::Batch.new.jobs { AfterCommit.perform_async(4) }

      assert_empty held
      assert_equal [bid], queued("tx").map { |job| job.fetch("bid") }
    end
  end

  # A class's client_class pushes its jobs (its subclasses' too, and one
  # given to set or client_push for a push), stays out of the job, and
  # shows in its options.
  def test_a_job_class_pushes_with_its_client_class
    Recording::PUSHED.clear

    assert_same Sidekiq::TransactionAwareClient, AfterCommit.get_sidekiq_options.fetch("client_class")
    assert_same Sidekiq::TransactionAwareClient, Inheriting.sidekiq_client_class
    assert_instance_of Sidekiq::TransactionAwareClient, Inheriting.build_client
    assert_instance_of Sidekiq::Client, Plain.build_client
    assert_nil Plain.sidekiq_client_class
    refute Plain.get_sidekiq_options.key?("client_class")
    refute AfterCommit.robin_options.key?("client_class")
    Plain.set(client_class: Recording).perform_async(5)
    AfterCommit.client_push("class" => AfterCommit, "args" => [6], "client_class" => Recording)

    assert_equal [[5], [6]], Recording::PUSHED.map { |item| item.fetch("args") }
    refute Recording::PUSHED.any? { |item| item.key?("client_class") }
    Plain.perform_async(7)

    assert_equal [[7]], queued("default").map { |job| job.fetch("args") }
  end

  # sidekiq_options keeps the client class on the class, out of the
  # options Robin pushes jobs with, and its other options as they were.
  def test_sidekiq_options_keeps_the_client_class_apart
    job = Class.new { include Sidekiq::Job }
    job.sidekiq_options(queue: "kept", client_class: Recording)

    assert_same Recording, job.sidekiq_client_class
    assert_equal "kept", job.robin_options.fetch("queue")
    refute job.robin_options.key?("client_class")
    assert_same Recording, job.get_sidekiq_options.fetch("client_class")
    job.sidekiq_options(queue: "again")

    assert_same Recording, job.sidekiq_client_class, "until another is given"
  end
end
