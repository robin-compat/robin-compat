# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/2.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] - 2026-12-06

### Added

- `Sidekiq::WebHelpers::SAFE_QPARAMS`, which dashboard extensions add
  their query parameters to as they load. sidekiq-status's dashboard
  page (Octobox) raised a `NameError` on it.
- `Sidekiq::Web.enable` and `disable`, Sidekiq 6.5's, as Avalon turns
  sessions off.
- sidekiq-cron 1's spellings of `Sidekiq::Cron::Job`'s methods:
  `should_enque?`, `enque!`, `test_and_enque_for_time!` and
  `remove_previous_enques`, which Panoptes' specs call.
- `Sidekiq::Extensions.enable_delay!`, which Panoptes calls as it boots.
  Sidekiq 6's `.delay` isn't provided, so it warns.
- `require "sidekiq/processor"`: `Sidekiq::Processor`, on Robin's
  processor, for apps' tests that drive one: given a job Sidekiq's fetch
  gave, it runs it through Robin's server path on the caller's thread,
  and started, it fetches and runs jobs on a thread of its own.
  Coursemology's specs run their jobs this way.
- `Sidekiq::Config::ERROR_HANDLER`, Robin's default error handler, which
  sidekiq-logstash takes out as the server starts. Bike Index's server
  raised a `NameError` on it.
- `Sidekiq::TransactionAwareClient`, and a job class's `client_class`
  option: a job pushed with it inside an Active Record transaction waits
  for the transaction to commit (on Robin's transactional push, from
  Rails 7.2), with its jid at once. GOV.UK's Whitehall pushes jobs this
  way.
- `require "sidekiq/scheduled"`: `Sidekiq::Scheduled::Enq#enqueue_jobs`
  pushes the jobs due by `Time.now` again, through its client (which a
  subclass may replace, as GitLab's routes each job to its Redis shard),
  and `Poller` and `config[:scheduled_enq]` are there for apps that
  build on them. Gumroad's and GitLab's tests use them.
- sidekiq-unique-jobs' conflict strategies of an app's own
  (`SidekiqUniqueJobs.config.add_strategy` and `strategies`, and
  `SidekiqUniqueJobs::OnConflict::Strategy`), called with each job a
  lock drops, as Gumroad marks a job for a trailing run, and
  `SidekiqUniqueJobs::LockArgs.call` and `LockDigest.call`.
- `unique_across_queues` for a lock taken while a job runs
  (`while_executing`): a job whose twin is running in any queue is
  dropped. Gumroad's receipt jobs lock this way.
- The `middlewares` and `custom` redis options, which redis-client
  takes, are taken and left out, as Robin reconnects and retries a
  server that's loading its data itself. Lago passes them.
- sidekiq-unique-jobs' `:raise` and `:reschedule` conflict strategies
  for a job whose twin is running (`on_conflict:` or
  `on_server_conflict:`): it raises `SidekiqUniqueJobs::Conflict`, so
  it's retried, or it's pushed again in 5 seconds. They dropped it.
  Gumroad's reminder jobs raise and its Stripe sync reschedules.
- `SidekiqUniqueJobs::Unlockable.unlock` and `delete!`, which release a
  job's locks. Gumroad frees a stuck import's lock this way.
- Under `Sidekiq::Testing`, `SidekiqUniqueJobs::Middleware::Server`
  releases a job's lock and takes the one it holds while it runs, as
  Robin's server does, so apps' tests that run jobs through it see the
  locks. (Elsewhere it only runs the job, as before.)
- `SidekiqUniqueJobs` and `Sidekiq::Scheduled` load when they're used,
  as GitLab prepends to `Sidekiq::Scheduled::Poller` without requiring
  it.
- `Sidekiq::JobLogger`, which GitLab's structured logger subclasses.
  Robin's server logs each job itself, so it doesn't use
  `config[:job_logger]`, which is logged.
- `Sidekiq::RedisConnection.create`, which makes a pool with Sidekiq's
  redis options, as GitLab makes one per Redis shard, and
  `Sidekiq::Middleware::Chain.new` on its own (with a config or none,
  yielding the chain), as labkit builds one.
- `require "sidekiq/version"` and `require "sidekiq/cron/version"` on
  their own, and `Sidekiq::RedisClientAdapter::CompatMethods`, which the
  connections `Sidekiq.redis` yields include, so a module prepended to it
  sees their commands. GitLab checks every command this way.
- gitlab-sidekiq-fetcher's `Sidekiq::InterruptionsExhausted`: a job
  class's `sidekiq_interruptions_exhausted` block is called for a job
  Robin gave up on after its process died while running it too many
  times.
- `Sidekiq::Capsule#tid`, the worker thread's id, which GitLab logs.
- A connection's `config` with no arguments tells where it goes (`db`,
  `host`, `port` and the rest), as redis-client's does, and
  `config[:lifecycle_events]` gives the lifecycle blocks by event.
  Gumroad's specs read both.
- `Sidekiq::JobRetry.new(capsule)` and `#local`, which records a failed
  job's retry (or moves it to the dead set) as Robin would and raises
  `Handled`, as apps' specs put jobs in the retry set, and
  `JobRetry::DEFAULT_MAX_RETRY_ATTEMPTS`.
- `Sidekiq::Client.via(pool)` points `Sidekiq.redis` and the API at that
  pool too, in its block, as on Sidekiq. GitLab moves jobs between its
  Redis shards so.
- `Sidekiq::Capsule#identity`, the process's, as GitLab tracks its jobs
  by it, and Robin's settings as methods of `Sidekiq::Config` itself,
  which RSpec's verifying doubles check.
- The `command_builder` redis option, which redis-client takes, is
  taken and left out.
- `require "sidekiq_unique_jobs/testing"`, which turns on Sidekiq's fake
  mode and loads sidekiq-unique-jobs' `have_valid_sidekiq_options` RSpec
  matcher.
- `Sidekiq::MAJOR`, `SidekiqUniqueJobs.logger`, and
  `SidekiqUniqueJobs.reflect`, whose callbacks are kept but not called
  (which is logged). GOV.UK's Publishing API didn't boot without them.
- `require "sidekiq-reliable-fetch"` and gitlab-sidekiq-fetcher's
  `Sidekiq::ReliableFetch.setup_reliable_fetch!`, which changes nothing,
  as Robin's fetch is always reliable. Manyfold sets it up.
- sidekiq-unique-jobs' `:replace` conflict strategy (`on_conflict:` or
  `on_client_conflict:`): a push whose lock another job holds, waiting in
  its queue, the schedule or the retries, deletes that job and takes its
  place. And `SidekiqUniqueJobs.use_config`, which sets the settings for
  a block, and `SidekiqUniqueJobs::Digests#delete_by_pattern`. GOV.UK's
  asset-manager uses all three.

### Changed

- robin-compat needs robin 0.3 (from 0.3.0 up to, not including, 0.4).
  GitLab's client middleware needs what robin 0.3.0 does: it gets the
  job's class as the push gave it, and returning `false` stops the push.
- Outside Robin's server in a Rails app, `Sidekiq.logger` (and a job's
  `logger`) is a `Sidekiq::Logger`, as on Sidekiq, that hands each line
  to `Rails.logger`, so lines still go where Rails sends them. It was
  `Rails.logger` itself, which PlanningAlerts' Sorbet signature and
  Publishing API's `expect_any_instance_of(Sidekiq::Logger)` refused.
- `Sidekiq.compatible_with` before 7.0 warns about a job's arguments
  that aren't JSON-native and pushes it, as Sidekiq 6.5 does by default,
  rather than raising. Panoptes passes a `Time`.
- Iterable jobs (`Sidekiq::IterableJob`) follow Sidekiq's lifecycle:
  `on_stop` runs whenever iterating stops, before `on_complete` too, and
  `throw :abort` ends the job as done (`throw :abort, false` stops it,
  to go on later). Bike Index's catalog sync releases its lock in
  `on_stop` and aborts with `throw :abort`.
- Robin's default logger is a `Sidekiq::Logger`, as Sidekiq's is. A
  logger of the app's own is left as it is.
- `Sidekiq::JobRetry::Skip` is a `Handled`, as on Sidekiq (it was
  `Robin::Discard`), and a job that raises either isn't retried: it's
  done. GitLab's job logger tells them apart this way.
- A job class's `perform_async` goes through `Sidekiq::Job::Setter`, as
  on Sidekiq, so a module an app prepends to `Setter#perform_async`
  sees every push. GitLab routes jobs to their Redis shard this way.

### Fixed

- Under sidekiq-unique-jobs' testing file, clearing a class's jobs in
  fake mode releases their locks, and clearing all jobs deletes every
  lock, as the gem's does. Octobox clears its jobs after each test, and
  a lock left behind kept a later test's job out.
- `require "sidekiq_unique_jobs/web"` loads `Sidekiq::Web`, as the gem's
  does. Ruby Toolbox's routes require only it before mounting the
  dashboard.
- A `Sidekiq::Work` an app builds (as search-api's specs do) gave its
  payload as JSON. It gives it as built, as on Sidekiq.
- A module an app prepends to `Sidekiq::Job::ClassMethods` (GitLab's
  check on `perform_async` inside a transaction) was skipped when the
  class methods were extended before Robin's, as
  `ActiveSupport::Concern` extends them. Robin's now always come after.
- A `sidekiq_retry_in` block is read when a job fails, so a test's stub
  of `sidekiq_retry_in_block` sets the retry's delay, as on Sidekiq.
- Jobs pushed through the Active Job wrapper itself
  (`JobWrapper.set(...).perform_in`) named Robin's wrapper class, so
  `JobWrapper.jobs` didn't list them. They name Sidekiq's, as the
  adapter's jobs do.
- Under `Sidekiq::Testing`, running an anonymous class's job inline
  raised a `TypeError`. It raises a `NameError`, as on Sidekiq.
- `require "sidekiq/job_retry"` on its own, before Sidekiq (as GitLab's
  `sidekiq-cluster` requires it), failed.
- Under `Sidekiq::Testing`'s fake mode, a job pushed with an `at` that
  isn't later than now (a bulk push staggered from now, say) lost it.
  It keeps it, as on Sidekiq.
- `find_job(nil)` on a sorted set (`Sidekiq::RetrySet.new.find_job(nil)`)
  raised a `NoMethodError`. It finds nothing, as on Sidekiq. Exercism
  looks up jobs by a jid Active Job's test adapter didn't give them.
- `perform_in`, `perform_at`, `set(wait:)`, `set(wait_until:)` and
  `Sidekiq::Client.enqueue_in` work out when a job runs from `Time.now`,
  as Sidekiq does, rather than the system clock, so a test that freezes
  or travels in time (`freeze_time`, Timecop) gets the time it expects.
  A time that isn't later than now pushes the job to its queue at once,
  as on Sidekiq. GOV.UK's email-alert-api compares the time exactly.

## [0.2.0] - 2026-12-02

### Added

- `Sidekiq::Logger::Formatters::Base`, which apps' own log formatters
  subclass (GOV.UK's JSON one does), with `tid`, `ctx`,
  `format_context` and `COLORS`.
- `require "sidekiq_unique_jobs/web"` loads, as `sidekiq/cron/web` does,
  logging that Robin's dashboard doesn't show unique job locks.
- Apps written for Sidekiq 6.5 can say so: `Sidekiq.compatible_with`
  takes 6.5, whose jobs record their times in seconds, as 7's do, and
  Sidekiq 6.5's settings on the module work (`Sidekiq.options`,
  `Sidekiq[:key]`, `Sidekiq.server_middleware`,
  `Sidekiq.default_worker_options`, `Sidekiq.error_handlers`,
  `Sidekiq.on` and the rest), as `config.log_formatter` does.
- For apps written for Sidekiq 6.5, `Sidekiq.redis` and
  `Sidekiq.redis_pool` give redis-rb clients, as Sidekiq 6.5's did.
- Sidekiq 6.5's `namespace` redis option puts every key under the
  namespace, and `reconnect_delay` and `reconnect_delay_max` are taken
  (and left to Robin, which reconnects itself).
- Rails 6.1, 7.0 and 7.1 support, with robin 0.2.0 (whose Rails
  integration needs 6.1 now): CI runs every test against each Rails
  release line from 6.1 (`RAILS_VERSION` picks one).
- Ruby 3.3 support, with robin 0.2.0 (which needs Ruby 3.3 now): CI runs
  every test on it.

### Fixed

- For apps written for Sidekiq before 7.1, a testing mode set without a
  block inside another mode's block holds for the rest of the block, as
  it did then.
- `get_sidekiq_options` gives a class's options with their values as
  given (`queue: :low` stays `:low`), as Sidekiq does, and before 8.0,
  the keys of Hash values as given too. It gave them as Robin reads
  them, in Strings. robin-compat's own code reads those now from
  `robin_sidekiq_options`.
- `require "sidekiq/middleware/i18n"` works: Sidekiq's middleware that
  saves `I18n.locale` in each job pushed and runs the job in it (or in
  `I18n.default_locale`, without one). The file wasn't there, so an app
  requiring it (diaspora*'s Sidekiq initializer does) failed to boot.
- `Sidekiq::Work.new` takes Sidekiq 7's form of a job's work, as apps
  build one in their tests: the payload's JSON, `run_at` in epoch
  seconds, and maybe no queue. It raised a `KeyError` for the missing
  queue, encoded the payload again and read `run_at` as milliseconds,
  failing Discourse's long-running job logger spec.
- `Sidekiq::Testing`'s fake mode reads `Time.now`, as Sidekiq's does, so
  a test's frozen or travelled clock (Rails' `freeze_time`, Timecop) sets
  a job's `enqueued_at` and whether it's due later. It read the system
  clock, so Discourse's specs, which freeze it and match a job's time,
  found no job. For an app written for Sidekiq 7, `enqueued_at` is
  `Time.now.to_f`, as there.
- A middleware chain's entries have `args` beside `klass`, as Sidekiq's
  do (with robin 0.2.0), so a chain can be rebuilt from its `entries`.
  Discourse's specs restore Sidekiq's server chain so, and the
  `NoMethodError` left rows they made in the database, failing about 40
  later specs.
- sidekiq-limit_fetch's queue limits work, on Robin's limiters.
  Removing the gem (which depends on the real Sidekiq), as the README
  says to, left `Sidekiq::Queue["name"].limit=` and
  `Sidekiq::LimitFetch` undefined, so Dawarich's reverse geocoding
  limits raised a NameError and nothing held its queue to its geocoding
  provider's rate. `limit=` and `process_limit=`, `:limits:` and
  `:process_limits:`, and `Sidekiq::LimitFetch::Global::Selector` (which
  apps prepend to) are there: a worker skips a queue at its limit, and a
  job over one is rescheduled, never counting as failing.
- A subclass of `Sidekiq::Web` can be mounted, as in Sidekiq, sharing
  its settings, and it may override Sidekiq 8's `safe_request?(env)` to
  refuse requests (answered by `deny`, with a 403). Its settings were its
  own and empty, so every request to Dawarich's subclass raised
  `undefined method 'reverse' for nil`. As in Sidekiq 8, `safe_request?`
  passes requests that change nothing and those the browser says came
  from the dashboard's own pages (`Sec-Fetch-Site: same-origin`).
- `multi(watch: keys)` on the connection `Sidekiq.redis` yields works,
  as with redis-client: the keys are watched, the block can read them to
  decide what to queue, and the transaction is dropped, returning `nil`,
  if one changed meanwhile. It raised an `ArgumentError`, failing
  Dawarich's geocoded-stats bookkeeping.
- Sidekiq's API (`Sidekiq::Queue`, `Sidekiq::ScheduledSet`,
  `Sidekiq::RetrySet` and the rest) loads when it's first used, without
  a `require "sidekiq/api"`. In a Sidekiq app something has always
  loaded it (`Sidekiq::Web`, sidekiq-cron and sidekiq-limit_fetch require
  it), and apps rely on that: Dawarich's user deletion failed to cancel
  the user's scheduled jobs, rescuing a NameError.
- `Sidekiq::Logger` is a `::Logger`, as in Sidekiq, so
  `config.logger = Sidekiq::Logger.new($stdout)` works. It was only a
  namespace for the formatters, and a server whose `configure_server`
  block made one (Dawarich's does) failed to boot with `undefined method
  'new' for module Sidekiq::Logger`. `Formatters::Plain` (Sidekiq 8) and
  `log_at` (Sidekiq 7) are there too.
- Redis errors from `Sidekiq.redis` and `Sidekiq.redis_pool` are
  redis-client's, as with Sidekiq, so an app's `rescue
  RedisClient::CommandError` (or `ConnectionError`, `TimeoutError` and
  the rest) catches them. robin-compat depends on the redis-client gem,
  as Sidekiq does: without it, the `RedisClient` constant an app named
  was undefined, and Feedbin's rescue of a RENAMENX of a missing key
  raised a NameError instead. Command errors take redis-client's class
  for their code (`WrongTypeError`, `NoScriptError` and so on), and each
  keeps Robin's error as its cause.
- A class that includes `Sidekiq::IterableJob` is a `Sidekiq::Job`, as
  in Sidekiq. It had all of `Sidekiq::Job`'s methods but not the module,
  so `include?(Sidekiq::Job)` and `< Sidekiq::Job` were false: HCB's
  check that every scheduled class is a job failed on its iterable job.
- sidekiq-throttled's `sidekiq_throttle` works, on Robin's limiters.
  Removing the gem (which depends on the real Sidekiq), as the README
  says to, left it undefined, so throttled job classes (47 of Forem's)
  failed to load. A job over a concurrency limit or a threshold is
  rescheduled, without counting as a failure, and `require
  "sidekiq/throttled"`, `Sidekiq::Throttled::Job` (and `Worker`),
  `sidekiq_throttle_as`, `Registry` and `configure` are there.
- sidekiq-unique-jobs' `lock:` options make Sidekiq jobs unique, as
  Robin's unique jobs. They were kept and silently ignored, so duplicates
  of every locked job ran, though the README said to remove the gem.
  `until_executed`, `until_executing`, `while_executing` and
  `until_and_while_executing` locks are followed, with `lock_ttl` and
  `lock_args_method`, and `SidekiqUniqueJobs.configure` (with `enabled`
  and `lock_ttl`) works without the gem. Options it doesn't follow are
  logged as a warning when a class loads.
- `require "sidekiq/fetch"` loads `Sidekiq::BasicFetch`, and a subclass
  set as `config[:fetch_class]` chooses the queues Robin's workers fetch
  from, with its `queues_cmd`. Sure's worker, whose fetch class holds
  its low-priority AI queue back while a chat needs the AI thread,
  failed to boot with "cannot load such file -- sidekiq/fetch". A
  `retrieve_work` of the class's own isn't called, as Robin fetches the
  jobs itself (Robin logs a warning). This needs robin 0.2.0, for its
  `queue_filter`.
- Iterable jobs run `on_start` and `on_resume` after `build_enumerator`,
  as Sidekiq's do, and none of the hooks when it returns nil. They ran
  before it, so Mastodon's terms of service worker, which loads its
  record in `build_enumerator`, failed in `on_start`. And `perform` can
  be called on a new instance, as apps' tests do: it failed with
  "undefined method '[]' for nil". This needs robin 0.2.0.
- A job with a `payload` of its own (a method, or `@payload`, as
  Mastodon's ActivityPub workers memoize their JSON in) keeps it. Robin
  set the job hash with `payload=`, so those workers sent the job hash
  in place of their JSON. This needs robin 0.2.0, which keeps the job
  hash in `robin_payload`.
- `Sidekiq::Testing` runs Active Job jobs: inline mode runs them as
  they're pushed, and in fake mode `Sidekiq::ActiveJob::Wrapper.jobs`
  (or Sidekiq 7's `JobWrapper`) lists them, and `drain`, `perform_one`
  and `Sidekiq::Job.drain_all` run them. Robin's wrapper, which they run
  on, is a Sidekiq job now, as Sidekiq's is. Inline mode failed with
  "undefined method 'process_job' for class Robin::ActiveJob::Wrapper",
  which made every `deliver_later` in an inline block fail.
- `Sidekiq::Cron::Support` is there, with sidekiq-cron's
  `safe_constantize` and `load_yaml`, and cron jobs and the schedule
  loader go through it as sidekiq-cron's do. Chatwoot's initializer
  parses its schedule with `load_yaml`, so its worker failed to boot
  with "uninitialized constant Sidekiq::Cron::Support".
- Job classes, their jobs and Active Job classes have
  `sidekiq_options_hash`, the class's options with their values as
  given (a Symbol stays one), which Sidekiq keeps in that class
  attribute. Apps' tests that checked an option with it failed with
  "undefined method".
- `Sidekiq::Config.new` takes no arguments, or Sidekiq's options, as
  Sidekiq's does, for a configuration of its own with Sidekiq's
  defaults. It required a Robin::Config, so apps' tests that built one
  failed with "wrong number of arguments".
- `require "sidekiq-scheduler/web"` loads `Sidekiq::Web`, as
  sidekiq-scheduler's does. Routes that required only it (Mastodon's do)
  failed to mount the dashboard with "uninitialized constant
  Sidekiq::Web".
- `bundle exec sidekiq` boots a Rails app with Active Job's `:sidekiq`
  adapter. It loaded Rails's own adapter instead, which failed with
  "sidekiq is not part of the bundle".
- `gem "robin-compat"` loads Pro's and Enterprise's interfaces, as Bundler
  loaded sidekiq-pro and sidekiq-ent when they were in the Gemfile.
  `Sidekiq::Client.reliable_push!` and `Sidekiq::Batch` were undefined
  in an initializer unless it required `sidekiq-pro`.

### Changed

- robin-compat is versioned on its own, no longer in step with robin. It
  depends on robin from 0.2.0 up to (not including) 0.3, so a release of
  either no longer needs one of the other.
- The README warns about gems that depend on the sidekiq gem, which bring
  the real Sidekiq back into the bundle.

## [0.1.2] - 2026-11-22

The first release, alongside Robin 0.1.2. See README.md.

### Added

- A Sidekiq-compatible interface (Sidekiq's OSS, Pro and Enterprise APIs)
  on Robin, working on Sidekiq's Redis data in place.
- Support for apps written for Sidekiq 8.0 (and Pro and Enterprise 8.0) as
  well as 8.1, following 8.0's rules where the two differ.
- sidekiq-cron's interface (`Sidekiq::Cron::Job`, `config/schedule.yml`),
  working on sidekiq-cron's jobs in Redis in place.
- sidekiq-scheduler's interface (the `:scheduler:` section of
  `config/sidekiq.yml`, `Sidekiq.schedule=`, `Sidekiq::Scheduler`),
  working on sidekiq-scheduler's schedule in Redis in place.
- Support for apps written for Sidekiq 7.0 to 7.3:
  `Sidekiq.compatible_with` names the version, and the forms Sidekiq 8
  dropped (error handlers with two parameters, `Sidekiq::Work` read as a
  Hash, nested testing modes) work whatever it is.
