# frozen_string_literal: true

require "redis_client"

module Sidekiq
  # Sidekiq's adapter of redis-client, of which robin-compat keeps the
  # commands module: an app may prepend to it (GitLab checks each command
  # this way), and Sidekiq.redis's connection includes it.
  class RedisClientAdapter
    module CompatMethods
      # The commands Sidekiq calls by name.
      USED_COMMANDS = %w[bitfield bitfield_ro del exists expire flushdb
        get hdel hget hgetall hincrby hlen hmget hset hsetnx incr incrby
        lindex llen lmove lpop lpush lrange lrem mget mset ping pttl
        publish rpop rpush sadd scard script set sismember smembers
        srem ttl type unlink zadd zcard zincrby zrange zrem
        zremrangebyrank zremrangebyscore].freeze

      USED_COMMANDS.each do |name|
        define_method(name) { |*args, **kwargs| call(name, *args, **kwargs) }
      end

      private

      # Any other command, by its name (conn.hmset(...)).
      # mutant:disable -- a command's arrays are flattened (see
      # RedisConnection.command), so passing +args+ splatted or not sends
      # the same command.
      def method_missing(name, *args, **kwargs) = call(name, *args, **kwargs)

      def respond_to_missing?(*) = true
    end
  end

  # What Sidekiq.redis yields: a Robin connection that speaks the
  # redis-client interface apps use with Sidekiq.
  #
  #   Sidekiq.redis do |conn|
  #     conn.set("lock", "1", nx: true, ex: 60)  # keyword arguments become flags
  #     conn.call("HGETALL", "h")                # => {"field" => "value"}
  #     conn.pipelined { |p| p.incr("a"); p.incr("b") }
  #   end
  #
  # Replies come back in the shapes RESP3 gives them, as redis-client
  # returns them: hashes for HGETALL and CONFIG GET, [member, score]
  # pairs for sorted-set ranges WITHSCORES, Floats for scores.
  #
  # Robin's Redis errors are raised as the redis-client errors Sidekiq
  # raises, which apps rescue (see RedisConnection.translating), from each
  # command and from Sidekiq.redis (which may fail to check one out).
  #
  # For apps written for Sidekiq 6.5 (Sidekiq.compatible_with = "6.5"),
  # Sidekiq.redis yields a redis-rb client instead, as Sidekiq 6.5 did,
  # from a pool of them for the same Redis (see RedisConnection.redis_rb_pool).
  module RedisConnection
    # Yields a connection from +robin+'s pool (a Robin::Config's, or with
    # Robin, its configuration's), as Sidekiq 7 and 8 yield one from
    # Sidekiq.redis. robin-compat's own code uses it, whatever
    # Sidekiq.compatible_with says.
    def self.with(robin = Robin) = translating { robin.redis { |conn| yield Connection.new(conn) } }

    # The redis-rb options for the Redis Robin's +options+ reach, for
    # Sidekiq 6.5's Sidekiq.redis: +name+ is the client's name (redis-rb's
    # +id+), and with Sentinels, +master_name+ is the master's (redis-rb's
    # +name+).
    def self.redis_rb_options(options)
      options = Robin::Redis::Connection.new(**options).options
      redis_rb = {**options.slice(:host, :port, :db, :path, :username, :password, :ssl, :ssl_params, :connect_timeout, :read_timeout, :write_timeout), id: options.fetch(:name)}.compact
      if (sentinels = Robin::Redis::Connection.sentinel_list(options.fetch(:sentinels)))
        login = {username: options.fetch(:sentinel_username), password: options.fetch(:sentinel_password)}.compact
        redis_rb.merge!(name: options.fetch(:master_name), role: :master, sentinels: sentinels.map { |host, port| {host:, port:, **login} })
      end
      redis_rb
    end

    # Sidekiq 6.5's pool of redis-rb clients, sized as it sized them: the
    # pool_size given, or the concurrency and 5 more in a server, and
    # otherwise RAILS_MAX_THREADS or 5. With a +namespace+, each is a
    # Redis::Namespace, as Sidekiq 6.5's were.
    # A pool of connections with Sidekiq's redis options (size, 5
    # without one, pool_timeout, url and the rest; pool_name and logger
    # are left out), as Sidekiq::RedisConnection.create makes one.
    def self.create(options = {})
      config = Config.new
      config.redis = {size: 5}.merge(options.transform_keys(&:to_sym).except(:pool_name, :logger))
      Pool.new(config.robin.redis_pool)
    end

    def self.redis_rb_pool(robin, env = ENV, namespace: nil)
      begin
        require "redis"
      rescue LoadError
        raise LoadError, "Sidekiq.redis yields redis-rb clients for apps written for Sidekiq 6.5: add the redis gem to the Gemfile"
      end
      require "connection_pool"
      if namespace
        begin
          require "redis/namespace"
        rescue LoadError
          raise LoadError, "the Redis namespace #{namespace.inspect} needs the redis-namespace gem in the Gemfile"
        end
      end
      options = robin.redis_options.except(:pool_size, :pool_timeout, :idle_timeout)
      size = robin.redis_options.fetch(:pool_size) { Robin.server? ? robin.total_concurrency + 5 : env.fetch("RAILS_MAX_THREADS", 5) }
      ConnectionPool.new(size:, timeout: robin.redis_options.fetch(:pool_timeout, 1)) do
        client = Redis.new(**redis_rb_options(options))
        namespace ? Redis::Namespace.new(namespace, redis: client) : client
      end
    end

    # Runs the block, raising a Robin Redis error from it as the
    # redis-client error Sidekiq would raise, with the same message and
    # backtrace, and the Robin error as its cause. A command error is
    # parsed as redis-client parses it, into the class for its code
    # (WRONGTYPE: RedisClient::WrongTypeError, and so on).
    def self.translating
      yield
    rescue Robin::Redis::CommandError => e
      raise like(RedisClient::CommandError.parse(e.message), e)
    rescue Robin::Redis::Pool::TimeoutError => e # waiting for a connection
      raise as(RedisClient::CheckoutTimeoutError, e)
    rescue Robin::Redis::TimeoutError => e
      raise as(RedisClient::ReadTimeoutError, e)
    rescue Robin::Redis::ConnectionError => e
      raise as(RedisClient::ConnectionError, e)
    rescue Robin::Redis::ProtocolError => e
      raise as(RedisClient::ProtocolError, e)
    end

    # mutant:disable -- an exception made from another (new(original))
    # takes its message, as new(original.message) does
    def self.as(error_class, original) = like(error_class.new(original.message), original)

    def self.like(error, original)
      error.set_backtrace(original.backtrace)
      error
    end
    private_class_method :as, :like

    # Turns call arguments into a command: keyword arguments become flags
    # (+true+ adds just the name, +false+/+nil+ leave it out, anything else
    # adds the name and the value), Arrays are flattened, Hashes splatted.
    def self.command(args, kwargs)
      command = args.flat_map { |arg| arg.is_a?(Hash) ? arg.to_a.flatten : arg }
      kwargs.each do |name, value|
        next unless value

        command << name.to_s.upcase
        command << value unless value.equal?(true)
      end
      command
    end

    # The RESP3-shaped reply to +command+ (see the module docs).
    def self.shape(command, reply)
      name, subcommand = command
      case name.to_s.upcase
      when "HGETALL" then reply.each_slice(2).to_h
      when "CONFIG" then subcommand.to_s.casecmp?("GET") ? reply.each_slice(2).to_h : reply
      when "ZSCORE", "ZINCRBY", "INCRBYFLOAT", "HINCRBYFLOAT"
        reply && Float(reply)
      when "ZMSCORE"
        reply.map { |score| score && Float(score) }
      when "ZPOPMIN", "ZPOPMAX"
        pairs(reply)
      when "ZRANGE", "ZRANGEBYSCORE", "ZREVRANGE", "ZREVRANGEBYSCORE", "ZRANDMEMBER", "ZUNION", "ZINTER", "ZDIFF"
        (command.any? { |arg| arg.to_s.casecmp?("WITHSCORES") }) ? pairs(reply) : reply
      else reply
      end
    end

    def self.pairs(reply) = reply.each_slice(2).map { |member, score| [member, Float(score)] }

    # Commands collected for a pipeline or transaction.
    class Collector
      attr_reader :commands

      def initialize
        @commands = []
      end

      def call(*args, **kwargs)
        @commands << RedisConnection.command(args, kwargs)
        nil
      end

      def method_missing(name, *args, **kwargs) = call(name.to_s, *args, **kwargs)

      def respond_to_missing?(*) = true
    end

    class Connection
      include RedisClientAdapter::CompatMethods

      def initialize(conn)
        @conn = conn
      end

      # The Robin::Redis::Connection underneath.
      attr_reader :conn

      # Where the connection goes, as redis-client's config tells it
      # (host, port, path for a Unix socket, db, username and ssl?), or,
      # given arguments, Redis's CONFIG command.
      Settings = Data.define(:host, :port, :path, :db, :username, :ssl) do
        alias_method :ssl?, :ssl
      end

      # mutant:disable -- a command's arrays are flattened (see
      # RedisConnection.command), so passing +args+ splatted or not sends
      # the same command.
      def config(*args)
        return call("CONFIG", *args) unless args.empty?

        Settings.new(**@conn.options.slice(*Settings.members))
      end

      def call(*args, **kwargs)
        command = RedisConnection.command(args, kwargs)
        RedisConnection.shape(command, RedisConnection.translating { @conn.call(*command) })
      end

      def blocking_call(timeout, *args, **kwargs)
        command = RedisConnection.command(args, kwargs)
        RedisConnection.shape(command, RedisConnection.translating { @conn.blocking_call(timeout || 0, *command) })
      end

      def pipelined
        collector = Collector.new
        yield collector
        replies = RedisConnection.translating { @conn.pipelined { |p| collector.commands.each { |command| p.call(*command) } } }
        collector.commands.zip(replies).map { |command, reply| RedisConnection.shape(command, reply) }
      end

      # A MULTI/EXEC transaction. With +watch+, as redis-client's
      # multi(watch:): the keys are watched first, so the block can read
      # them (through this connection) to decide what to queue, and the
      # transaction is dropped, returning nil, if one changed meanwhile.
      # They're unwatched if the block raises.
      def multi(watch: nil, &)
        return watched(watch, &) if watch

        collector = Collector.new
        yield collector
        replies = RedisConnection.translating { @conn.multi { |tx| collector.commands.each { |command| tx.call(*command) } } }
        collector.commands.zip(replies).map { |command, reply| RedisConnection.shape(command, reply) }
      end

      # Iterates with SCAN (or SSCAN, HSCAN, ZSCAN on +key+), yielding each
      # element (HSCAN and ZSCAN: each [field, value] or [member, score]).
      def scan(*args, **kwargs, &) = cursor_scan("SCAN", nil, args, kwargs, &)

      def sscan(key, *args, **kwargs, &) = cursor_scan("SSCAN", key, args, kwargs, &)

      def hscan(key, *args, **kwargs, &) = cursor_scan("HSCAN", key, args, kwargs, &)

      def zscan(key, *args, **kwargs, &) = cursor_scan("ZSCAN", key, args, kwargs, &)

      # INFO as a Hash (section headers and blank lines left out).
      def info(*sections)
        call("INFO", sections).each_line.with_object({}) do |line, info|
          key, value = line.chomp.split(":", 2)
          info[key] = value if value
        end
      end

      def exists?(*keys) = call("EXISTS", keys).positive?

      def evalsha(sha, keys = [], argv = []) = call("EVALSHA", sha, keys.size, keys, argv)

      def close = @conn.close

      def connected? = true

      private

      def watched(keys)
        call("WATCH", keys)
        collector = Collector.new
        begin
          yield collector
        rescue
          call("UNWATCH")
          raise
        end
        RedisConnection.translating do
          # Not Robin's multi, which takes an aborted EXEC's nil for a reply.
          exec = @conn.pipelined do |p|
            p.call("MULTI")
            collector.commands.each { |command| p.call(*command) }
            p.call("EXEC")
          end.last
          error = exec&.find { |reply| reply.instance_of?(Robin::Redis::CommandError) }
          raise error if error

          exec && collector.commands.zip(exec).map { |command, reply| RedisConnection.shape(command, reply) }
        end
      end

      def cursor_scan(command, key, args, kwargs, &block)
        return to_enum(:cursor_scan, command, key, args, kwargs) unless block

        pairs = %w[HSCAN ZSCAN].include?(command)
        cursor = "0"
        loop do
          cursor, items = call(command, *key, cursor, args, **kwargs)
          items = items.each_slice(2).map { |a, b| [a, (command == "ZSCAN") ? Float(b) : b] } if pairs
          items.each(&block)
          break if cursor == "0"
        end
      end
    end

    # What Sidekiq.redis_pool returns: Robin's pool, yielding Connections.
    class Pool
      def initialize(pool)
        @pool = pool
      end

      # The Robin::Redis::Pool underneath.
      attr_reader :pool

      def with
        RedisConnection.translating { @pool.with { |conn| yield Connection.new(conn) } }
      end
      alias_method :then, :with

      def size = @pool.size

      def shutdown(&) = @pool.shutdown
    end
  end
end
