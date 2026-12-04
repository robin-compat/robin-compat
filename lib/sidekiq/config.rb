# frozen_string_literal: true

require "delegate"

module Sidekiq
  # What Sidekiq.configure_server and friends yield: Robin's configuration
  # with Sidekiq's names. Anything it doesn't translate goes straight to
  # the Robin::Config underneath (+robin+).
  class Config < SimpleDelegator
    # The error handler a config starts with: Robin's, which logs the
    # error. Apps take it out (config.error_handlers.delete, as
    # sidekiq-logstash does) to log errors their own way.
    ERROR_HANDLER = Robin::Config::DEFAULT_ERROR_HANDLER

    # config[:name] keys and the Robin settings they read and write.
    SETTINGS = {
      concurrency: :concurrency, timeout: :timeout, max_retries: :max_retries,
      dead_max_jobs: :dead_max_jobs, dead_timeout_in_seconds: :dead_timeout,
      average_scheduled_poll_interval: :poll_interval, poll_interval_average: :poll_interval,
      backtrace_cleaner: :backtrace_cleaner, max_iteration_runtime: :max_iteration_runtime,
      labels: :labels, tag: :tag, environment: :environment, queues: :queues,
      error_handlers: :error_handlers, death_handlers: :death_handlers, lifecycle_events: :lifecycle
    }.freeze

    # Redis options Sidekiq takes that Robin names differently (or, like
    # the client's driver choice, reconnecting, redis-client middlewares
    # with their +custom+ data and its command builder, doesn't need:
    # Robin reconnects and retries a LOADING server itself).
    REDIS_RENAMES = {size: :pool_size, network_timeout: :timeout}.freeze
    REDIS_IGNORED = %i[
      driver reconnect_attempts reconnect_delay reconnect_delay_max role protocol id middlewares custom
      command_builder
    ].freeze

    # Wraps +robin+, a Robin::Config. Given options instead (or nothing),
    # as Sidekiq::Config.new(options = {}) takes them, it's a new
    # configuration with Sidekiq's defaults and those settings
    # (config[:name] keys).
    def initialize(robin = {})
      options = {}
      unless Robin::Config === robin
        options = robin
        robin = Sidekiq.defaults!(Robin::Config.new)
      end
      super
      @extra = {}
      merge!(options)
    end

    def robin = __getobj__

    # config[:fetch_class]: Robin's workers fetch from the queues its
    # queues_cmd lists (see Sidekiq::FetchFilter).
    def fetch_class=(klass)
      require "sidekiq/fetch"
      self.queue_filter = klass && FetchFilter.for(klass, robin)
    end

    # config[:job_logger]: Robin's server logs each job itself, so a job
    # logger of the app's own isn't used, which is logged.
    def warn_job_logger(klass)
      return if klass.nil? || klass.name == "Sidekiq::JobLogger"

      logger.warn("config[:job_logger] = #{klass} isn't used: Robin logs each job itself")
    end
    private :warn_job_logger

    # -- Sidekiq's hash access -----------------------------------------------

    def [](key)
      setting = SETTINGS[key.to_sym]
      setting ? public_send(setting) : @extra[key.to_sym]
    end

    def []=(key, value)
      key = key.to_sym
      if (setting = SETTINGS[key])
        public_send(:"#{setting}=", value)
      else
        self.fetch_class = value if key == :fetch_class
        warn_job_logger(value) if key == :job_logger
        @extra[key] = value
      end
    end

    def fetch(key, *default, &)
      key?(key) ? self[key] : @extra.fetch(key.to_sym, *default, &)
    end

    def key?(key) = SETTINGS.key?(key.to_sym) || @extra.key?(key.to_sym)

    def merge!(hash)
      hash.each { |key, value| self[key] = value }
      self
    end

    def dig(*keys) = keys.drop(1).reduce(self[keys.first]) { |value, key| value&.dig(key) }

    # -- settings with other names ----------------------------------------------

    def average_scheduled_poll_interval=(seconds)
      self.poll_interval = seconds
    end

    def strict_args!(mode = :raise)
      self.strict_args = mode
    end

    # The logger's formatter (Sidekiq 6.5's config.log_formatter).
    def log_formatter = logger.formatter

    def log_formatter=(formatter)
      logger.formatter = formatter
    end

    # Silences logging when set to nil, as Sidekiq does.
    def logger=(logger)
      robin.logger = logger || ::Logger.new(nil)
    end

    def default_capsule(&)
      capsule("default", &)
    end

    # Sidekiq's redis options, translated: +size+ is the pool size,
    # +network_timeout+ every timeout, +name+ the Sentinel master's name
    # when +sentinels+ are given. Sidekiq 6.5's +namespace+ (with
    # redis-namespace) puts every key Sidekiq names under
    # "<namespace>:", as the key prefix, and Robin's own keys under
    # "<namespace>:robin:" (until another namespace is given).
    def redis=(options)
      options = options.transform_keys(&:to_sym)
      if (namespace = options[:namespace])
        @namespace = namespace
        self.key_prefix = "#{namespace}:"
        self.internal_key_prefix = "#{namespace}:robin:"
      end
      robin_options = options.except(*REDIS_IGNORED, :name, :namespace, *REDIS_RENAMES.keys)
      if (size = options[:size])
        robin_options[:pool_size] = size
      end
      if (timeout = options[:network_timeout] || options[:timeout])
        robin_options.delete(:timeout)
        robin_options.merge!(connect_timeout: timeout, read_timeout: timeout, write_timeout: timeout)
      end
      if options[:sentinels] && (name = options[:name])
        robin_options[:master_name] = name
      end
      robin.redis = robin_options
    end

    def redis_pool
      return RedisConnection::Pool.new(robin.redis_pool) unless Sidekiq.compatible_before?("7.0")

      # (A new pool when the redis options change, closing the old one's
      # connections: with reload, as shutdown is a Redis command too.)
      unless @redis_rb_options.equal?(redis_options)
        @redis_rb_pool&.reload(&:close)
        @redis_rb_options = redis_options
        @redis_rb_pool = RedisConnection.redis_rb_pool(robin, namespace: @namespace)
      end
      @redis_rb_pool
    end

    # Yields a connection from the pool: for apps written for Sidekiq 6.5,
    # a redis-rb client (Redis) from a pool of them, as Sidekiq 6.5 did,
    # with redis-rb's replies (true or false from SISMEMBER, SET NX...) and
    # errors (Redis::CommandError).
    def redis(&) = redis_pool.with(&)

    def redis_info = redis(&:info)

    # Middleware chains with Sidekiq's extra methods.
    def server_middleware
      chain = Middleware::Chain.new(robin.server_middleware)
      yield chain if block_given?
      chain
    end

    def client_middleware
      chain = Middleware::Chain.new(robin.client_middleware)
      yield chain if block_given?
      chain
    end

    # Lifecycle events. :beat runs on every heartbeat; :heartbeat on the
    # first one only (Sidekiq also runs it after Redis comes back).
    def on(event, &block)
      case event.to_sym
      when :beat then robin.on(:heartbeat, &block)
      when :heartbeat
        fired = false
        robin.on(:heartbeat) do
          next if fired

          fired = true
          block.call
        end
      else robin.on(event.to_sym, &block)
      end
    end

    def reap_idle_redis_connections(timeout = nil)
      robin.redis = redis_options.merge(idle_timeout: timeout) if timeout
    end

    def thread_priority=(_priority)
    end

    # -- Sidekiq Pro and Enterprise -----------------------------------------

    # Robin's fetch is always reliable, with crash recovery and poison
    # pill detection.
    def super_fetch!(&)
    end

    # Robin's scheduler always moves due jobs atomically.
    def reliable_scheduler!
    end

    # Robin keeps hourly metrics for config.metrics_retention_days.
    def retain_history(days = nil, &)
      self.metrics_retention_days = days if days
    end

    def dogstatsd=(factory)
      require "sidekiq/pro/metrics"
      Pro::Metrics.install(robin, factory)
    end

    def periodic(&block)
      require "sidekiq/periodic"
      robin.periodic { |registry| block.call(Periodic::Manager.new(registry)) }
    end

    def to_s = "#<Sidekiq::Config #{robin}>"
    alias_method :inspect, :to_s

    # Error handlers written for Sidekiq 7 take (error, context), and
    # those for Sidekiq 8 (error, context, config). As in Sidekiq 7.3, a
    # handler with two parameters gets the first two, with the config in
    # the context as :_config. (Otherwise as Robin::Config#handle_exception.)
    module ErrorHandlers
      def self.parameter_count(handler) = (handler.is_a?(Proc) ? handler : handler.public_method(:call)).parameters.size

      def handle_exception(ex, context = {})
        error_handlers.each do |handler|
          if ErrorHandlers.parameter_count(handler) == 2
            handler.call(ex, {_config: self}.merge(context))
          else
            handler.call(ex, context, self)
          end
        rescue => e
          logger.error "!!! error handler raised: #{e.class}: #{e}"
        end
      end
    end
    Robin::Config.prepend(ErrorHandlers)

    # Robin's settings, each a method of this class too (not only through
    # the delegation), as RSpec's verifying doubles of Sidekiq::Config
    # check (instance_double(Sidekiq::Config, queues: [...]), as GitLab's
    # specs make).
    (Robin::Config.public_instance_methods(false) - public_instance_methods).each do |name|
      define_method(name) { |*args, **kwargs, &block| robin.public_send(name, *args, **kwargs, &block) }
    end
  end
end
