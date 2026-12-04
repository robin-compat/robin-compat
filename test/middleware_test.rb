# frozen_string_literal: true

require_relative "test_helper"

class MiddlewareChainTest < RobinCompatTest
  cover "Sidekiq::Middleware::Chain*"
  cover "Sidekiq::ServerMiddleware*"

  class A
    def call(*) = yield
  end

  class B < A; end

  class Shared
    include Robin::Middleware::Stateless

    def call(*) = yield
  end

  class Helper
    include Sidekiq::ServerMiddleware

    def call(*) = yield
  end

  def chain = @chain ||= Sidekiq::Middleware::Chain.new(Robin::Middleware::Chain.new(config))

  # Sidekiq's Chain.new takes a config, or nothing, and yields the chain,
  # as labkit builds its own: a chain of its own on that config's Robin
  # config, or Robin's.
  def test_a_chain_of_its_own
    built = Sidekiq::Middleware::Chain.new { |c| c.add(A) }
    sidekiq = Sidekiq::Config.new(config)
    other = Robin::Config.new

    assert_equal [A], built.map(&:klass)
    assert_same Robin.config, built.__getobj__.instance_variable_get(:@config)
    assert_same Robin.config, Sidekiq::Middleware::Chain.new(Sidekiq).__getobj__.instance_variable_get(:@config)
    assert_same config, Sidekiq::Middleware::Chain.new(sidekiq).__getobj__.instance_variable_get(:@config)
    assert_same other, Sidekiq::Middleware::Chain.new(other).__getobj__.instance_variable_get(:@config)
    assert_same other, Sidekiq::Middleware::Chain.new(Sidekiq::Config.new(other)).__getobj__.instance_variable_get(:@config)
    own_config = Class.new(Robin::Config).new

    assert_same own_config, Sidekiq::Middleware::Chain.new(own_config).__getobj__.instance_variable_get(:@config)
    ran = []
    built.add(B)

    assert_equal :done, built.invoke(nil, {}, "q") { (ran << :job) && :done }
    assert_equal [:job], ran
    assert_empty Sidekiq::Middleware::Chain.new.to_a
    own = Class.new(Robin::Middleware::Chain).new(config)

    assert_same own, Sidekiq::Middleware::Chain.new(own).__getobj__
  end

  # As Discourse's specs restore Sidekiq's server chain after changing it.
  def test_a_chain_can_be_rebuilt_from_its_entries
    sidekiq = Sidekiq::Config.new(config)
    sidekiq.server_middleware { |c| c.clear.add(A).add(Shared, :x, 2) }
    saved = sidekiq.server_middleware.entries.dup
    sidekiq.server_middleware.clear
    saved.each { |entry| sidekiq.server_middleware.add entry.klass, *entry.args }

    assert_equal [[A, []], [Shared, [:x, 2]]], sidekiq.server_middleware.entries.map { |entry| [entry.klass, entry.args] }
  end

  def test_changes_return_the_wrapper
    assert_same chain, chain.add(A)
    assert_same chain, chain.prepend(B)
    assert_same chain, chain.insert_before(A, Shared)
    assert_same chain, chain.insert_after(A, Helper)
    assert_equal [B, Shared, A, Helper], chain.to_a.map(&:klass)
    assert_same chain, chain.remove(B)
    assert_true chain.include?(A)
    assert_false chain.include?(B)
    assert_same chain, chain.copy_for(:capsule)
    assert_same chain, chain.clear
    assert_empty chain.to_a
  end

  def test_retrieve_builds_the_middleware
    chain.add(A).add(Shared)
    first = chain.retrieve
    second = chain.retrieve

    assert_equal [A, Shared], first.map(&:class)
    refute_same first.first, second.first
    assert_same first.last, second.last
  end

  def test_server_middleware_helpers
    helper = Helper.new
    helper.config = config

    assert_same config, helper.config
    assert_same config.logger, helper.logger
    assert_equal "PONG", helper.redis(&:ping)
    assert_instance_of Sidekiq::RedisConnection::Pool, helper.redis_pool
    assert_same Sidekiq::ServerMiddleware, Sidekiq::ClientMiddleware
  end
end

class LoggerAndRetryTest < RobinCompatTest
  cover "Sidekiq::Context*"
  cover "Sidekiq::JobRetry*"
  cover "Sidekiq::Logger*"

  def test_context
    seen = Sidekiq::Context.with(jid: "j") do
      Sidekiq::Context.add(:extra, 1)
      Sidekiq::Context.current.dup
    end

    assert_equal({jid: "j", extra: 1}, seen)
    assert_empty Sidekiq::Context.current
  ensure
    Thread.current[Robin::Context::KEY] = nil
  end

  def test_formatters_and_retry_exceptions
    assert_same Robin::JobLogger::Formatter, Sidekiq::Logger::Formatters::Pretty
    assert_same Robin::JobLogger::Formatter, Sidekiq::Logger::Formatters::WithoutTimestamp
    assert_same Robin::JobLogger::JSONFormatter, Sidekiq::Logger::Formatters::JSON
    assert_same Robin::JobLogger::Formatter, Sidekiq::Logger::Formatters::Plain
  end

  # An app's formatter subclasses Base, as GOV.UK's JSON one does.
  class AppFormatter < Sidekiq::Logger::Formatters::Base
    def call(severity, _time, _progname, message) = "#{tid} #{ctx.to_a.inspect}#{format_context} #{severity}: #{message}"
  end

  def test_an_apps_formatter_subclasses_base
    formatter = AppFormatter.new
    line = Sidekiq::Context.with(jid: "j", tags: %w[a b]) { formatter.call("INFO", Time.now, nil, "hi") }

    assert_equal "#{Robin::JobLogger.tid} [[:jid, \"j\"], [:tags, [\"a\", \"b\"]]] jid=j tags=a,b INFO: hi", line
    assert_equal "", formatter.format_context
    assert_equal " k=v l=x,y", formatter.format_context(k: "v", l: Class.new(Array).new(%w[x y]))
    assert_kind_of ::Logger::Formatter, formatter
    assert_equal "\e[1;31mERROR\e[0m", Sidekiq::Logger::Formatters::Base::COLORS.fetch("ERROR")
    assert_predicate Sidekiq::Logger::Formatters::Base::COLORS, :frozen?
  ensure
    Thread.current[Robin::Context::KEY] = nil
  end

  # Apps make one: config.logger = Sidekiq::Logger.new($stdout).
  def test_sidekiq_logger_is_a_logger
    io = StringIO.new
    logger = Sidekiq::Logger.new(io, level: :info)
    logger.formatter = Sidekiq::Logger::Formatters::Plain.new

    assert_kind_of ::Logger, logger
    assert_equal :inner, logger.log_at(:debug) { logger.debug("inner") && :inner }
    logger.debug("outer")
    config.logger = logger

    assert_same logger, Sidekiq.logger
    assert_includes io.string, "inner"
    refute_includes io.string, "outer"
    assert_operator Sidekiq::JobRetry::Skip, :<, Sidekiq::JobRetry::Handled
    assert_operator Sidekiq::JobRetry::Handled, :<, RuntimeError
  end
end

module IterableTestJobs
  class Rows
    include Sidekiq::IterableJob

    sidekiq_options queue: "rows"

    def build_enumerator(rows, cursor:) = array_enumerator(rows, cursor: cursor)

    def each_iteration(row, _rows) = (@seen ||= []) << row

    attr_reader :seen
  end

  # Loads its record in build_enumerator and uses it in on_start, as
  # Mastodon's terms of service worker does.
  class Notify
    include Sidekiq::IterableJob

    def build_enumerator(name, cursor:)
      return if name.nil?

      @record = name
      array_enumerator([1, 2], cursor: cursor)
    end

    def on_start = events << [:start, @record]

    def on_complete = events << :complete

    def each_iteration(item, _name) = events << item

    def events = @events ||= []
  end

  # Records its hooks, and stops as its argument says: throw :abort
  # (done), throw :abort, false (stopped) or with another value.
  class Stopping
    include Sidekiq::IterableJob

    def build_enumerator(_how, cursor:) = array_enumerator([1, 2, 3], cursor: cursor)

    def each_iteration(item, how)
      events << item
      case how
      when "abort" then throw :abort if item == 2
      when "done" then throw :abort, true if item == 2
      when "pause" then throw :abort, false if item == 2
      when "odd" then throw :abort, :odd
      end
    end

    def on_stop = events << :stop

    def on_complete = events << :complete

    def events = @events ||= []
  end
end

class IterableJobTest < RobinCompatTest
  cover "Sidekiq::Job::Iterable*"

  def test_sidekiq_iterable_jobs_are_robin_iterable_jobs
    assert_same Sidekiq::Job::Iterable, Sidekiq::IterableJob
    assert_includes IterableTestJobs::Rows.ancestors, Robin::IterableJob
    assert_equal "rows", IterableTestJobs::Rows.get_sidekiq_options["queue"]
    assert_operator Sidekiq::Job::Interrupted, :<, RuntimeError
    klass = Class.new { include Sidekiq::IterableJob }
    ancestors = klass.ancestors

    assert_operator ancestors.index(Sidekiq::Job::InstanceMethods), :<, ancestors.index(Robin::IterableJob)
    assert_operator ancestors.index(Robin::IterableJob), :<, ancestors.index(Sidekiq::Job::Iterable)
    assert_operator ancestors.index(Sidekiq::Job::Iterable::Lifecycle), :<, ancestors.index(Robin::IterableJob)
    # As in Sidekiq, it's a Sidekiq::Job: apps check (HCB's schedule spec
    # does).
    assert_operator klass, :<, Sidekiq::Job
    assert_operator ancestors.index(Sidekiq::Job), :<, ancestors.index(Robin::IterableJob)
    assert_includes ancestors, Robin::Job
    assert_includes klass.singleton_class.ancestors, Sidekiq::Job::ClassMethods
  end

  # As in Sidekiq: on_start runs once build_enumerator has, a job whose
  # build_enumerator returns nil runs no hooks, and a job's perform may be
  # called on a new instance (apps' tests do).
  def test_hooks_run_in_sidekiqs_order_on_a_new_instance
    job = IterableTestJobs::Notify.new
    job.perform("terms")
    skipped = IterableTestJobs::Notify.new
    skipped.perform(nil)

    assert_equal [[:start, "terms"], 1, 2, :complete], job.events
    assert_empty skipped.events
  end

  # As in Sidekiq, on_stop runs whenever iterating stops, before
  # on_complete too, and throw :abort ends the job (done), or with false
  # stops it to go on later.
  def test_sidekiqs_lifecycle
    # (Each with state from an earlier run, as a resumed job has.)
    %w[abort done].each { |how| redis("HSET", config.key("iter", "it-#{how}"), "cursor", '{"c":null}', "iterations", "0") }
    done, aborted, finished, paused = %w[all abort done pause].map do |how|
      job = IterableTestJobs::Stopping.new
      job.jid = "it-#{how}"
      job.perform(how)
      job
    end

    assert_equal [1, 2, 3, :stop, :complete], done.events
    assert_equal [1, 2, :stop, :complete], aborted.events
    assert_equal [1, 2, :stop, :complete], finished.events
    assert_equal [1, 2, :stop], paused.events
    assert_equal 0, redis("EXISTS", config.key("iter", "it-abort"), config.key("iter", "it-done"))
    assert_equal({"c" => 0}, JSON.parse(redis("HGET", config.key("iter", "it-pause"), "cursor")))
    error = assert_raises(RuntimeError) { IterableTestJobs::Stopping.new.perform("odd") }
    assert_equal "Unexpected thrown value: :odd", error.message
  end

  # Run by Robin, a job stopped with throw :abort, false goes back on its
  # queue, to go on later.
  def test_a_job_stopped_with_abort_false_is_requeued
    log = StringIO.new
    config.logger = Logger.new(log)
    job = IterableTestJobs::Stopping.new
    job.jid = "it-requeued"
    job.robin_payload = {"class" => IterableTestJobs::Stopping.name, "args" => ["pause"], "jid" => "it-requeued", "queue" => "rows"}
    job.perform("pause")

    assert_equal [["pause"]], redis("LRANGE", key("queue:rows"), 0, -1).map { |raw| JSON.parse(raw).fetch("args") }
    assert_includes log.string, "IterableTestJobs::Stopping jid=it-requeued aborted after 1 iterations; requeued"
  end

  def test_helpers
    job = IterableTestJobs::Rows.new

    assert_nil job.arguments
    job.robin_payload = {"args" => [[1, 2]]}

    assert_equal [[1, 2]], job.arguments
    assert_equal :ok, job.around_iteration { :ok }
    job.jid = "it1"
    job.cancel!

    assert Robin::Cancellation.cancelled?("it1", config: config)
  end

  def test_csv_batches_enumerator
    job = IterableTestJobs::Rows.new
    rows = (1..5).zip

    assert_equal [[[[1], [2]], 0], [[[3], [4]], 1], [[[5]], 2]], job.csv_batches_enumerator(rows, cursor: nil, batch_size: 2).to_a
    assert_equal [[[[5]], 2]], job.csv_batches_enumerator(rows, cursor: 1, batch_size: 2).to_a
    assert_equal [100, 1], job.csv_batches_enumerator((1..101).zip, cursor: nil).map { |batch, _| batch.size }
  end

  def test_active_record_relations_enumerator
    relation = FakeRelation.new((1..5).to_a)
    job = IterableTestJobs::Rows.new
    batches = job.active_record_relations_enumerator(relation, cursor: nil, batch_size: 2).to_a

    assert_equal [[[1, 2], 2], [[3, 4], 4], [[5], 5]], batches.map { |rel, last| [rel.ids, last] }
    assert_equal [[[5], 5]], job.active_record_relations_enumerator(relation, cursor: 4, batch_size: 2).to_a.map { |rel, last| [rel.ids, last] }
    many = FakeRelation.new((1..101).to_a)

    assert_equal [[100, 100], [1, 101]], job.active_record_relations_enumerator(many, cursor: nil).map { |rel, last| [rel.ids.size, last] }
  end

  # Just enough of an ActiveRecord relation for the batch enumerators:
  # conditions and limits apply when it's loaded, as in SQL.
  class FakeRelation
    Record = Struct.new(:id)

    def initialize(ids, after: nil, limit: nil)
      @ids = ids
      @after = after
      @limit = limit
    end

    def ids = to_a.map(&:id)

    def primary_key = "id"

    def where(conditions)
      return FakeRelation.new(@ids & conditions.fetch("id"), after: @after, limit: @limit) if conditions.is_a?(Hash)

      FakeRelation.new(@ids, after: conditions.last, limit: @limit)
    end

    def reorder(*) = self

    def limit(count) = FakeRelation.new(@ids, after: @after, limit: count)

    def to_a
      ids = @after ? @ids.select { |id| id > @after } : @ids
      (@limit ? ids.first(@limit) : ids).map { |id| Record.new(id) }
    end

    def arel_table = self

    def [](_column) = Column.new

    # Builds the "id > cursor" condition.
    class Column
      def gt(value) = [:gt, value]
    end
  end
end
