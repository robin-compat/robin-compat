# frozen_string_literal: true

require_relative "test_helper"

class RedisConnectionTest < RobinCompatTest
  cover "Sidekiq::RedisConnection*"
  cover "Sidekiq::Config#redis"
  cover "Sidekiq::Config#redis_pool"

  def conn(&) = Sidekiq.redis(&)

  # Stands in for a Robin connection (or pool): records what it's sent
  # and answers +reply+.
  class Fake
    attr_reader :sent

    def initialize(reply = nil)
      @reply = reply
      @sent = []
    end

    def call(*args) = (@sent << args) && @reply

    def blocking_call(timeout, *args) = (@sent << [timeout, *args]) && @reply

    def close = :closed

    def shutdown = :shut_down
  end

  # -- Sidekiq 6.5's redis-rb clients ------------------------------------------

  def test_sidekiq_6_5_yields_redis_rb_clients
    Sidekiq.compatible_with = "6.5"
    Sidekiq.redis do |r|
      assert_instance_of Redis, r
      assert_equal [true, false, false], [r.set(key("lock"), 1, nx: true, ex: 5), r.set(key("lock"), 1, nx: true), r.sismember(key("set"), "a")]
      assert_raises(Redis::CommandError) { r.call("NOPE") }
    end

    assert_equal "1", redis("GET", key("lock"))
    assert_same Sidekiq.redis_pool, Sidekiq.default_configuration.redis_pool
    assert_equal 5, Sidekiq.redis_pool.size
  end

  def test_sidekiq_7_yields_robin_connections
    Sidekiq.redis { |r| assert_instance_of Sidekiq::RedisConnection::Connection, r }

    assert_instance_of Sidekiq::RedisConnection::Pool, Sidekiq.redis_pool
  end

  # Sidekiq's commands go through RedisClientAdapter::CompatMethods, so a
  # module an app prepends to it sees them, as GitLab's checks do.
  def test_commands_go_through_compat_methods
    seen = []
    watcher = Module.new do
      define_method(:set) { |*args, **kwargs| (seen << [:set, args]) && super(*args, **kwargs) }
      define_method(:method_missing) { |name, *args, **kwargs| (seen << [name, args]) && super(name, *args, **kwargs) }
    end
    Sidekiq::RedisClientAdapter::CompatMethods.prepend(watcher)
    Sidekiq.redis do |conn|
      assert_equal "OK", conn.set(key("cm"), "1")
      assert_equal "1", conn.get(key("cm"))
      assert_equal 1, conn.hset(key("h"), "f", "v")
      assert_equal "v", conn.hget(key("h"), "f")
      assert_equal "OK", conn.setex(key("cm2"), 10, "2")
      assert_respond_to conn, :anything
    end

    assert_equal [[:set, [key("cm"), "1"]], [:setex, [key("cm2"), 10, "2"]]], seen
    assert_includes Sidekiq::RedisClientAdapter::CompatMethods::USED_COMMANDS, "zadd"
    assert_predicate Sidekiq::RedisClientAdapter::CompatMethods::USED_COMMANDS, :frozen?
  ensure
    # (It stays prepended, with no methods left.)
    watcher.instance_methods.each { |name| watcher.send(:remove_method, name) }
  end

  # A connection's config, as redis-client's tells where it goes.
  def test_a_connections_config
    settings = Sidekiq.redis(&:config)
    # (The test Redis may be a TCP or a Unix socket URL.)
    expected = Robin::Redis::Connection::DEFAULTS.merge(Robin::Redis::Connection.parse_url(REDIS_URL))

    assert_equal expected.values_at(:host, :port, :path, :db, :username, :ssl),
      settings.to_h.values_at(:host, :port, :path, :db, :username, :ssl)
    assert_false settings.ssl?
  end

  def test_new_redis_options_get_a_new_pool_of_redis_rb_clients
    Sidekiq.compatible_with = "6.5"
    sidekiq = Sidekiq.default_configuration
    old = sidekiq.redis_pool
    client = old.with { |r| r.tap(&:ping) }
    sidekiq.redis = {url: REDIS_URL, size: 2}

    refute_same old, sidekiq.redis_pool
    assert_equal 2, sidekiq.redis_pool.size
    refute_predicate client, :connected?
    assert_equal "PONG", sidekiq.redis(&:ping)
  end

  def test_redis_rb_options
    options = Sidekiq::RedisConnection.method(:redis_rb_options)
    url = options.call(url: "redis://u:p@h:1234/3", name: "app", read_timeout: 2)

    assert_equal({host: "h", port: 1234, db: 3, username: "u", password: "p", ssl: false, ssl_params: {}, connect_timeout: 1.0, read_timeout: 2, write_timeout: 3.0, id: "app"}, url)
    assert_equal({path: "/tmp/r.sock", db: 0}, options.call(url: "unix:///tmp/r.sock").slice(:host, :path, :db, :port).except(:port).merge(host: nil).compact)
    sentinels = options.call(sentinels: ["s1:26380", {host: "s2"}], master_name: "mymaster", sentinel_password: "sp")

    assert_equal [{host: "s1", port: 26_380, password: "sp"}, {host: "s2", port: 26_379, password: "sp"}], sentinels.fetch(:sentinels)
    assert_equal ["mymaster", :master, false], [sentinels.fetch(:name), sentinels.fetch(:role), sentinels.key?(:id)]
    assert_equal [{host: "s1", port: 26_379, username: "su"}], options.call(sentinels: ["s1"], master_name: "m", sentinel_username: "su").fetch(:sentinels)
  end

  def test_redis_rb_pools_are_sized_as_sidekiq_6_5_sized_them
    pool = Sidekiq::RedisConnection.method(:redis_rb_pool)

    assert_equal [5, 1], pool_shape(pool.call(config, {}))
    assert_equal [8, 1], pool_shape(pool.call(config, {"RAILS_MAX_THREADS" => "8"}))
    begin
      Robin.instance_variable_set(:@server, true)

      assert_equal [config.total_concurrency + 5, 1], pool_shape(pool.call(config, {}))
    ensure
      Robin.instance_variable_set(:@server, nil)
    end
    config.redis = {url: REDIS_URL, pool_size: 3, pool_timeout: 2, idle_timeout: 60}

    assert_equal [3, 2], pool_shape(pool.call(config, {}))
    assert_equal "PONG", pool.call(config).with(&:ping)
  end

  def test_redis_rb_pools_load_what_they_need
    required = recording_requires(Sidekiq::RedisConnection) { Sidekiq::RedisConnection.redis_rb_pool(config) }

    assert_equal %w[redis connection_pool], required
  end

  # Robin's connections, as Sidekiq 7's Sidekiq.redis yields them, with a
  # connection that can't be checked out raising redis-client's error.
  def test_with_yields_robin_connections
    Sidekiq.compatible_with = "6.5"

    pong = Sidekiq::RedisConnection.with do |c|
      assert_instance_of Sidekiq::RedisConnection::Connection, c
      c.call("PING")
    end

    assert_equal "PONG", pong
    other = Robin::Config.new
    other.redis = {url: REDIS_URL, pool_size: 1, pool_timeout: 0.01}
    held = Queue.new
    holder = Thread.new { other.redis { held << true && sleep(1) } }
    held.pop

    assert_raises(RedisClient::CheckoutTimeoutError) { Sidekiq::RedisConnection.with(other) { nil } }
  ensure
    holder&.kill&.join
    other&.redis_pool&.shutdown
  end

  # Sidekiq 6.5's namespace: its clients name keys under it, as
  # redis-namespace's do, so the app sees Sidekiq's keys by their names.
  def test_a_namespace_gives_namespaced_redis_rb_clients
    Sidekiq.compatible_with = "6.5"
    sidekiq = Sidekiq.default_configuration
    sidekiq.redis = {url: REDIS_URL, namespace: "#{key_prefix_for_test}app"}
    Sidekiq.redis { |r| r.set("lock", "1") }

    assert_equal "1", redis("GET", key("app:lock"))
    Sidekiq.redis { |r| assert_instance_of Redis::Namespace, r }
    required = recording_requires(Sidekiq::RedisConnection) { Sidekiq::RedisConnection.redis_rb_pool(config, namespace: "app") }

    assert_equal %w[redis connection_pool redis/namespace], required
  end

  def test_a_namespace_needs_the_redis_namespace_gem
    redis_connection = Sidekiq::RedisConnection
    redis_connection.define_singleton_method(:require) { |path| (path == "redis/namespace") ? raise(LoadError, "cannot load such file -- redis/namespace") : super(path) }
    error = assert_raises(LoadError) { redis_connection.redis_rb_pool(config, namespace: "app") }

    assert_equal 'the Redis namespace "app" needs the redis-namespace gem in the Gemfile', error.message
  ensure
    redis_connection.singleton_class.remove_method(:require)
  end

  def test_redis_rb_needs_the_redis_gem
    redis_connection = Sidekiq::RedisConnection
    redis_connection.define_singleton_method(:require) { |path| (path == "redis") ? raise(LoadError, "cannot load such file -- redis") : super(path) }
    error = assert_raises(LoadError) { redis_connection.redis_rb_pool(config) }

    assert_equal "Sidekiq.redis yields redis-rb clients for apps written for Sidekiq 6.5: add the redis gem to the Gemfile", error.message
  ensure
    redis_connection.singleton_class.remove_method(:require)
  end

  def pool_shape(pool) = [pool.size, pool.instance_variable_get(:@timeout)]

  def test_commands_take_flags_and_flatten_arguments
    command = Sidekiq::RedisConnection.method(:command)

    assert_equal ["SET", "k", "v", "EX", 60, "NX"], command.call(["SET", "k", "v"], {ex: 60, nx: true, xx: false, px: nil})
    assert_equal ["HSET", "h", "a", 1, "b", 2], command.call(["HSET", "h", {"a" => 1, "b" => [2]}], {})
    # Any Hash (HashWithIndifferentAccess, say) is splatted.
    assert_equal ["HSET", "h", "a", 1], command.call(["HSET", "h", Class.new(Hash).new.merge!("a" => 1)], {})
    assert_equal ["DEL", "a", "b"], command.call(["DEL", %w[a b]], {})
  end

  def test_what_is_sent
    fake = Fake.new(1)
    c = Sidekiq::RedisConnection::Connection.new(fake)
    c.get("k")
    c.exists?("a", "b")
    c.evalsha("sha")
    c.evalsha("sha", ["k"])
    c.blocking_call(2, "BLPOP", "q", 2)
    c.blocking_call(nil, "LPOP", "q")
    hash = Sidekiq::RedisConnection::Connection.new(Fake.new(%w[a 1])).blocking_call(1, "HGETALL", "h")
    collector = Sidekiq::RedisConnection::Collector.new
    collector.set("k", ["v"], nx: true)

    assert_equal [%w[get k], %w[EXISTS a b], ["EVALSHA", "sha", 0], ["EVALSHA", "sha", 1, "k"],
      [2, "BLPOP", "q", 2], [0, "LPOP", "q"]], fake.sent
    assert_equal [%w[set k v NX]], collector.commands
    assert_equal({"a" => "1"}, hash)
    assert_nil collector.call("GET", "k")
    assert_respond_to collector, :anything
    assert_same :closed, c.close
    assert_same :shut_down, Sidekiq::RedisConnection::Pool.new(fake).shutdown { nil }
  end

  # Waiting too long for one of the pool's connections raises
  # redis-client's error, as Sidekiq's pool does.
  def test_a_pool_checkout_timeout_is_redis_clients
    busy = Object.new
    busy.define_singleton_method(:with) { |&| raise Robin::Redis::Pool::TimeoutError, "no connection" }

    assert_raises(RedisClient::CheckoutTimeoutError) { Sidekiq::RedisConnection::Pool.new(busy).with { nil } }
  end

  def test_info_parses_lines
    c = Sidekiq::RedisConnection::Connection.new(Fake.new("# Server\r\nredis_version:8.0.1\r\nexecutable:C:\\redis\r\n\r\nempty:\r\n"))

    assert_equal({"redis_version" => "8.0.1", "executable" => "C:\\redis", "empty" => ""}, c.info)
  end

  def test_commands_as_methods_and_keyword_flags
    k = key("k")
    conn do |c|
      assert_equal "OK", c.set(k, "v", ex: 60, nx: true)
      assert_nil c.set(k, "w", nx: true), "NX: not set again"
      assert_nil c.call("SET", k, "w", xx: false, nx: true)
      assert_equal "v", c.get(k)
      assert_operator c.ttl(k), :>, 50
      assert_equal "OK", c.call("SET", k, "w", px: 5_000, keepttl: nil)
      assert_true c.exists?(k)
      assert_false c.exists?(key("missing"))
      assert_equal 2, c.call("RPUSH", key("l"), %w[a b])
      assert_equal 1, c.hset(key("h"), {"f" => "1"})
    end
  end

  def test_replies_take_resp3_shapes
    conn do |c|
      c.hset(key("h"), "a", "1", "b", "2")
      c.zadd(key("z"), 1.5, "m", 2, "n")

      assert_equal({"a" => "1", "b" => "2"}, c.hgetall(key("h")))
      assert_equal({"a" => "1", "b" => "2"}, c.call(:hgetall, key("h")))
      assert_equal({}, c.hgetall(key("none")))
      assert_in_delta(1.5, c.zscore(key("z"), "m"))
      assert_nil c.zscore(key("z"), "x")
      assert_equal [1.5, nil], c.zmscore(key("z"), "m", "x")
      assert_in_delta(3.5, c.zincrby(key("z"), 2, "m"))
      assert_equal [["n", 2.0], ["m", 3.5]], c.zrange(key("z"), 0, -1, withscores: true)
      assert_equal [["m", 3.5], ["n", 2.0]], c.call("ZREVRANGE", key("z"), 0, -1, "WITHSCORES")
      assert_equal [["n", 2.0]], c.zrangebyscore(key("z"), 0, 3, "withscores")
      assert_equal [["m", 3.5]], c.zrevrangebyscore(key("z"), 5, 3, withscores: true)
      assert_equal %w[n m], c.zrange(key("z"), 0, -1)
    end
  end

  def test_every_sorted_set_reply_with_scores_takes_pairs
    conn do |c|
      c.zadd(key("z"), 1.5, "m", 2, "n")

      assert_equal [["m", 1.5]], c.call(:zrange, key("z"), 0, 0, :withscores)
      assert_equal [["m", 1.5], ["n", 2.0]], c.call("ZUNION", 1, key("z"), "WITHSCORES")
      assert_equal [["m", 1.5], ["n", 2.0]], c.call("ZINTER", 1, key("z"), "WITHSCORES")
      assert_equal [["m", 1.5], ["n", 2.0]], c.call("ZDIFF", 1, key("z"), "WITHSCORES")
      assert_includes [[["m", 1.5]], [["n", 2.0]]], c.call("ZRANDMEMBER", key("z"), 1, "WITHSCORES")
    end
  end

  def test_pops_floats_and_config_take_resp3_shapes
    conn do |c|
      c.zadd(key("z"), 2, "n", 3.5, "m")

      assert_equal [["n", 2.0]], c.zpopmin(key("z"))
      assert_equal [["m", 3.5]], c.zpopmax(key("z"))
      assert_in_delta(1.5, c.incrbyfloat(key("f"), 1.5))
      assert_in_delta(0.5, c.hincrbyfloat(key("h"), "c", 0.5))
      assert_equal ["maxmemory"], c.config("get", "maxmemory").keys
      assert_equal ["maxmemory"], c.config(:get, "maxmemory").keys
      assert_equal %w[maxclients maxmemory], c.config("GET", "maxmemory", "maxclients").keys.sort
      assert_equal "OK", c.config("RESETSTAT")
      assert_kind_of Array, c.config("HELP")
    end
  end

  def test_pipelines_and_transactions
    replies = conn do |c|
      c.pipelined do |p|
        p.set(key("a"), "1")
        p.call("HSET", key("h"), "f", "v")
        p.hgetall(key("h"))
      end
    end

    assert_equal ["OK", 1, {"f" => "v"}], replies
    replies = conn do |c|
      c.multi do |tx|
        tx.incr(key("n"))
        tx.zadd(key("z"), 1, "m")
        tx.zscore(key("z"), "m")
      end
    end

    assert_equal [1, 1, 1.0], replies
    assert_respond_to Sidekiq::RedisConnection::Collector.new, :anything
  end

  # redis-client's optimistic transactions, as Dawarich's stats use them:
  # read a watched key, then queue commands depending on it.
  def test_transactions_watching_keys
    version = key("version")
    conn do |c|
      c.set(version, "1")
      replies = c.multi(watch: [version]) do |tx|
        tx.del(version) if c.get(version) == "1"
        tx.zadd(key("z"), 2, "m")
        tx.zscore(key("z"), "m")
      end

      assert_equal [1, 1, 2.0], replies
      assert_nil c.get(version)
      assert_empty c.multi(watch: version) { nil }
    end
  end

  # Robin's connection, recording the commands called on it.
  class Recording < SimpleDelegator
    def sent = @sent ||= []

    def call(*args)
      sent << args
      super
    end
  end

  # A plain transaction watches nothing, and a watching one sends WATCH
  # alone, the transaction going in one pipeline.
  def test_what_transactions_call
    conn do |c|
      recording = Recording.new(c.conn)
      connection = Sidekiq::RedisConnection::Connection.new(recording)

      assert_equal ["OK"], connection.multi { |tx| tx.set(key("plain"), "1") }
      assert_empty recording.sent
      assert_equal ["OK"], connection.multi(watch: [key("plain")]) { |tx| tx.set(key("plain"), "2") }
      assert_equal [["WATCH", key("plain")]], recording.sent
    end
  end

  # A watched key that changes drops the transaction: nil, and nothing
  # queued runs.
  def test_a_changed_watched_key_drops_the_transaction
    watched = key("watched")
    conn do |c|
      result = c.multi(watch: [watched, key("other")]) do |tx|
        c.set(watched, "changed elsewhere")
        tx.set(key("queued"), "1")
      end

      assert_nil result
      assert_nil c.get(key("queued"))
    end
  end

  def test_a_watching_block_that_raises_unwatches
    watched = key("watched")
    conn do |c|
      assert_raises(ArgumentError) { c.multi(watch: [watched]) { raise ArgumentError } }
      c.set(watched, "changed")

      assert_equal ["OK"], c.multi { |tx| tx.set(key("after"), "1") }, "not still watching"
    end
  end

  def test_errors_in_a_watched_transaction_are_raised
    conn do |c|
      c.set(key("s"), "text")
      error = assert_raises(RedisClient::WrongTypeError) { c.multi(watch: [key("s")]) { |tx| tx.lpush(key("s"), "a") } }

      assert_equal "WRONGTYPE", error.code
      assert_raises(RedisClient::CommandError) { c.multi(watch: [key("s")]) { |tx| tx.call("NO-SUCH-COMMAND") } }
      replies = c.multi(watch: [key("s")]) do |tx|
        tx.set(key("s"), "1")
        tx.incr(key("s"))
      end

      assert_equal ["OK", 2], replies
    end
  end

  def test_scans_iterate_every_element
    conn do |c|
      5.times { |i| c.set(key("str#{i}"), i) }
      c.sadd(key("set"), %w[a b])
      c.hset(key("h"), "f", "v", "g", "w")
      c.zadd(key("z"), 2, "m", 3, "n")

      assert_equal 5, c.scan(match: key("str*")).count
      assert_equal 5, c.scan("MATCH", key("str*"), count: 1).to_a.size
      assert_equal %w[a b], c.sscan(key("set")).sort
      assert_equal [%w[f v], %w[g w]], c.hscan(key("h")).to_a.sort
      assert_equal [["m", 2.0], ["n", 3.0]], c.zscan(key("z")).to_a.sort
      found = []
      c.scan(match: key("str1")) { |k| found << k }
      c.sscan(key("set"), match: "a") { |m| found << m }
      c.hscan(key("h"), match: "f") { |pair| found << pair }
      c.zscan(key("z"), match: "m") { |pair| found << pair }
      c.sscan(key("set"), "MATCH", "b") { |m| found << m }
      c.hscan(key("h"), "MATCH", "g") { |pair| found << pair }
      c.zscan(key("z"), "MATCH", "n") { |pair| found << pair }

      assert_equal [key("str1"), "a", %w[f v], ["m", 2.0], "b", %w[g w], ["n", 3.0]], found
    end
  end

  def test_info_blocking_calls_and_scripts
    conn do |c|
      info = c.info

      assert_match(/\A\d+\.\d+\.\d+\z/, info.fetch("redis_version"))
      refute info.key?("# Server")
      assert c.info("memory").key?("used_memory")
      refute c.info("memory").key?("redis_version")
      c.rpush(key("q"), "job")

      assert_equal [key("q"), "job"], c.blocking_call(1, "BRPOP", key("q"), 1)
      assert_nil c.blocking_call(nil, "LPOP", key("q"))
      sha = c.script("load", "return ARGV[1] .. KEYS[1]")

      assert_equal "x#{key("k")}", c.evalsha(sha, [key("k")], ["x"])
      assert_equal "y", c.evalsha(c.script("load", "return ARGV[1]"), [], ["y"])
      assert_true c.connected?
      assert_respond_to c, :any_command_at_all
      assert_instance_of Robin::Redis::Connection, c.conn
    end
  end

  def test_close
    conn do |c|
      c.close

      assert_equal "PONG", c.ping, "reconnects"
    end
  end

  def test_pool
    pool = Sidekiq.redis_pool

    assert_same config.redis_pool, pool.pool
    assert_equal "PONG", pool.with(&:ping)
    assert_equal "PONG", pool.then(&:ping)
    assert_equal config.redis_pool.size, pool.size
    pool.shutdown

    assert_equal "PONG", pool.with(&:ping)
  end

  # As with Sidekiq, apps rescue redis-client's errors (Feedbin's
  # dequeue_ids rescues RedisClient::CommandError for a RENAMENX of a key
  # that's gone).
  def test_command_errors_are_redis_clients
    error = assert_raises(RedisClient::CommandError) do
      conn { |c| c.pipelined { |p| p.renamenx(key("gone"), key("other")) } }
    end

    assert_instance_of RedisClient::CommandError, error
    assert_equal ["ERR no such key", "ERR"], [error.message, error.code]
    assert_instance_of Robin::Redis::CommandError, error.cause
    assert_equal error.cause.backtrace, error.backtrace
    conn { |c| c.set(key("string"), "1") }
    wrong = assert_raises(RedisClient::WrongTypeError) { Sidekiq.redis_pool.with { |c| c.lpush(key("string"), "a") } }

    assert_equal "WRONGTYPE", wrong.code
    # Inside the block too, where apps rescue them.
    caught = conn do |c|
      [
        -> { c.lpush(key("string"), "a") },
        -> { c.blocking_call(1, "BLPOP", key("string"), 1) },
        -> { c.pipelined { |p| p.lpush(key("string"), "a") } },
        -> { c.multi { |tx| tx.lpush(key("string"), "a") } }
      ].map do |command|
        command.call
      rescue RedisClient::WrongTypeError => e
        e.code
      end
    end

    assert_equal %w[WRONGTYPE] * 4, caught
    assert_false Sidekiq::RedisConnection.respond_to?(:like)
    assert_false Sidekiq::RedisConnection.respond_to?(:as)
  end

  def test_connection_errors_are_redis_clients
    {
      Robin::Redis::Pool::TimeoutError => RedisClient::CheckoutTimeoutError,
      Robin::Redis::TimeoutError => RedisClient::ReadTimeoutError,
      Robin::Redis::ConnectionError => RedisClient::ConnectionError,
      Robin::Redis::ProtocolError => RedisClient::ProtocolError
    }.each do |robin, redis_client|
      error = assert_raises(redis_client) { Sidekiq::RedisConnection.translating { raise robin, "down" } }

      assert_instance_of redis_client, error
      assert_equal "down", error.message
      assert_instance_of robin, error.cause
    end
    assert_raises(ArgumentError) { Sidekiq::RedisConnection.translating { raise ArgumentError } }
    assert_equal :ok, Sidekiq::RedisConnection.translating { :ok }
  end

  # Sidekiq::RedisConnection.create makes a pool with Sidekiq's redis
  # options, as GitLab makes one per Redis shard.
  def test_create
    pool = Sidekiq::RedisConnection.create("url" => REDIS_URL, :size => 3, :pool_timeout => 2, "pool_name" => "shard", :logger => Logger.new(nil))

    assert_instance_of Sidekiq::RedisConnection::Pool, pool
    assert_equal 3, pool.size
    assert_equal "PONG", pool.with { |conn| conn.call("PING") }
    assert_instance_of Robin::Redis::Pool, pool.pool
    refute_same Robin.config.redis_pool, pool.pool
    assert_equal 5, Sidekiq::RedisConnection.create(url: REDIS_URL).size
    # (Made without connecting.)
    assert_equal 5, Sidekiq::RedisConnection.create.size
  end
end
