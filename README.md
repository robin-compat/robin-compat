# robin-compat

A Sidekiq-compatible interface for [Robin](https://github.com/sferik/robin):
run your Sidekiq app on Robin without changing its code. robin-compat
provides Sidekiq's interface on top of Robin: job classes,
`sidekiq_options`, the client, configuration, `config/sidekiq.yml`, the
`sidekiq` command, the testing API, the data API, `Sidekiq::Web`, and
Sidekiq Pro's and Enterprise's APIs. Robin reads and writes Sidekiq's
Redis data where it is, so you switch without draining any queue.

Robin and robin-compat are free software under the LGPL-3.0, including
the features Sidekiq sells as Pro and Enterprise.

It matches Sidekiq 6.5 to 8.1, with Pro and Enterprise, and
`Sidekiq::VERSION` is 8.1.0. Apps written for Sidekiq 6.5 or 7 say so
(see [Coming from Sidekiq 7](#coming-from-sidekiq-7-or-65)). Where 8.0 and 8.1
differ, it follows 8.0,
whose rules are looser: a job with `retry_for` also stops at its retry
count, and `perform_inline` takes arguments JSON would change (a Symbol
becomes a String) where 8.1 raises. It also takes the forms of Sidekiq 7
that 8.0 dropped: error handlers with two parameters (`->(error,
context)`), `Sidekiq::Work` read as a Hash (`work["queue"]`), and testing
modes nested in each other's blocks.

> robin-compat is an independent project. It is not affiliated with,
> sponsored by or endorsed by Contributed Systems LLC or Mike Perham.
> Sidekiq, Sidekiq Pro and Sidekiq Enterprise are trademarks of
> Contributed Systems LLC, and are named here only to say what
> robin-compat is compatible with. It contains none of Sidekiq's code.

## Upgrading from Sidekiq

### 1. Change your Gemfile

```diff
-gem "sidekiq"
+gem "robin-compat"
```

If you use Sidekiq Pro or Enterprise, remove them and their gem source
too:

```diff
-source "https://gems.contribsys.com/" do
-  gem "sidekiq-pro"
-  gem "sidekiq-ent"
-end
```

If you use sidekiq-cron or sidekiq-scheduler, remove them too, since they
depend on the real Sidekiq:

```diff
-gem "sidekiq-cron"
-gem "sidekiq-scheduler"
```

robin-compat provides their interfaces, and runs the jobs they saved in
Redis where they are. If your schedules use natural language ("every day
at five", or durations like "2 hours and 30 minutes"), add the fugit gem
to your Gemfile, which both brought in.

Other gems that depend on the sidekiq gem bring it back:
sentry-sidekiq, rspec-sidekiq, sidekiq-unique-jobs, sidekiq-throttled,
sidekiq-limit_fetch, gitlab-sidekiq-fetcher, sidekiq-failures,
sidekiq-status, sidekiq_alive, yabeda-sidekiq and judoscale-sidekiq,
among others. Bundler then installs the real Sidekiq
next to robin-compat, and whichever comes first on the load path is the
Sidekiq your app gets (usually the real one, so it fails to boot or runs
on Sidekiq without saying so). Remove those gems before you switch (Robin
has unique jobs, rate limiters, job progress and a health check built in,
and robin-compat keeps sidekiq-unique-jobs', sidekiq-throttled's and
sidekiq-limit_fetch's options working: see below),
and check that `Gemfile.lock` lists no
`sidekiq` gem after `bundle install`. A gem your app uses that only one of
them brought in goes too, so add it to the Gemfile (request_store-sidekiq
brings in request_store, for one).

Then `bundle install`. That's the only change to your app. Everything else
keeps working as written:

- `require "sidekiq"`, `"sidekiq/web"`, `"sidekiq/api"`,
  `"sidekiq/testing"`, `"sidekiq-pro"`, `"sidekiq-ent"`, and
  `"sidekiq/middleware/i18n"` (each job runs in the locale it was
  pushed in)
- job classes (`include Sidekiq::Job`, `Sidekiq::Worker`), `sidekiq_options`,
  `sidekiq_retry_in`, `sidekiq_retries_exhausted`, `perform_async`,
  `perform_in`, `perform_at`, `perform_bulk`, `set`, `perform_inline`
- `Sidekiq.configure_server` and `configure_client` blocks, server and
  client middleware, error and death handlers, lifecycle events
- `config/sidekiq.yml` (queues and weights, concurrency, capsules,
  environment sections, other settings) and `bundle exec sidekiq`
- Active Job's `:sidekiq` adapter, and `sidekiq_options` on Active Job
  classes, on Rails 6.1 and newer (CI tests each release line from 6.1)
- `Sidekiq::Testing` (fake, inline and disabled modes, `jobs`, `drain`)
- `Sidekiq::Stats`, `Queue`, `ScheduledSet`, `RetrySet`, `DeadSet`,
  `ProcessSet`, `Workers`
- `Sidekiq::Deploy.mark!` (`require "sidekiq/deploy"`): the dashboard's
  metrics charts show each deploy
- `Sidekiq::Scheduled::Enq#enqueue_jobs` (`require "sidekiq/scheduled"`),
  which pushes the jobs due by `Time.now` again through its client, as
  tests that promote due retries call it. Robin's server moves due jobs
  itself, so `Sidekiq::Scheduled::Poller` is there to build on, not to
  run
- `Sidekiq::Processor` (`require "sidekiq/processor"`), which runs a job
  Sidekiq's fetch gave (`processor.send(:process, unit)`), or fetches
  and runs jobs on its own thread (`start`, `terminate`), through Robin's
  server path, as apps' tests drive one
- `Sidekiq::JobRetry.new(capsule).local(job, json, queue) { ... }`, which
  records a failed job's retry as Robin would and raises `Handled`, and
  `Sidekiq::Client.via(pool) { ... }`, inside which `Sidekiq.redis` and
  the API use that pool too
- `Sidekiq::JobLogger` (`require "sidekiq/job_logger"`), to subclass or
  call, `Sidekiq::RedisConnection.create`, `Sidekiq::Middleware::Chain.new`,
  and `require "sidekiq/version"`, as gems and apps build on them. Robin's
  server logs each job itself, so it doesn't use `config[:job_logger]`
- `mount Sidekiq::Web => "/sidekiq"`, with `Sidekiq::Web.use` middleware
  (basic auth, say) and Enterprise's `Sidekiq::Web.authorize`
- `Thread.current[:sidekiq_capsule]` in jobs, and
  `Sidekiq::Client#normalize_item`
- Pro: batches and their callbacks (with `invalidate_all` and
  `invalidate_jids`), `reliable_push!`, `super_fetch!`, expiring jobs,
  queue pausing, StatsD metrics (`config.dogstatsd`)
- Enterprise: rate limiters, unique jobs, periodic jobs, encryption,
  leader election, `sidekiqswarm`
- sidekiq-cron: `Sidekiq::Cron::Job` (`create`, `find`, `all`, `destroy`,
  `enable!`, `disable!`, `enqueue!`, `load_from_hash!`...), namespaces,
  `Sidekiq::Cron.configure`, and `config/schedule.yml`, loaded as each
  server starts. Jobs sidekiq-cron and Robin enqueue claim each tick in
  Redis the same way, so the two can run side by side while you switch.
- sidekiq-scheduler: the `:scheduler:` section of `config/sidekiq.yml`
  (`cron`, `every`, `interval`, `at` and `in` schedules, `enabled`,
  `dynamic`, `listened_queues_only`), `Sidekiq.schedule=`,
  `Sidekiq.set_schedule`, `Sidekiq.get_schedule`,
  `Sidekiq::Scheduler.reload_schedule!` and its other methods, and the
  enabled states its web UI toggles. Robin claims each cron tick in Redis
  as sidekiq-scheduler does, so the two can run side by side too.
- sidekiq-unique-jobs: `lock:` and its other options on Sidekiq jobs, as
  Robin's unique jobs. `until_executed` and `until_executing` locks are
  taken as a job is pushed and released when it succeeds or starts.
  `while_executing` drops a job whose twin (same class, queue and lock
  arguments, or the same class and lock arguments in any queue with
  `unique_across_queues`) is running, and `until_and_while_executing`
  does both.
  `lock_ttl` (or `SidekiqUniqueJobs.config.lock_ttl`, and 30 days without
  either) caps a lock, and `lock_args_method` (or a `lock_args` class
  method) picks the arguments that count. `SidekiqUniqueJobs.configure`
  still works, `enabled = false` turns locks off, as apps do in their
  tests, and `SidekiqUniqueJobs.use_config(enabled: true) { }` turns them
  on for a block. The `:replace` strategy (`on_conflict:` or
  `on_client_conflict:`) works: a push whose lock another job holds,
  waiting in its queue, the schedule or the retries, deletes that job and
  takes its place. A strategy of the app's own
  (`SidekiqUniqueJobs.config.add_strategy` with a
  `SidekiqUniqueJobs::OnConflict::Strategy` subclass) is called with each
  job its lock drops. `SidekiqUniqueJobs::LockArgs.call` and
  `LockDigest.call` give a job hash's lock arguments and digest, and
  `SidekiqUniqueJobs::Digests.new.delete_by_pattern` deletes locks. What
  isn't followed is logged as a class loads: `until_expired` locks go
  when the job succeeds, and the gem's other conflict strategies drop the
  duplicate, as `:log` does, except for a job whose twin is running,
  where `:raise` raises `SidekiqUniqueJobs::Conflict` (so it's retried)
  and `:reschedule` pushes it again in 5 seconds.
  `SidekiqUniqueJobs::Unlockable.unlock` and `delete!` release a job's
  locks, and under `Sidekiq::Testing`,
  `SidekiqUniqueJobs::Middleware::Server` takes and releases them as
  Robin's server does, for tests that run jobs through it. As with the gem, a lock
  on an Active Job class makes no job unique (each has a new `job_id`),
  and Robin's `robin_options unique_for:` does.
- sidekiq-throttled: `include Sidekiq::Throttled::Job` and
  `sidekiq_throttle` (`concurrency:` and `threshold:` limits, one or a
  list, with `limit`, `period`, `ttl` and `key_suffix`, any of them a
  Proc given the job's arguments, and `observer:`), `sidekiq_throttle_as`
  and `Sidekiq::Throttled::Registry`, on Robin's limiters. A job over a
  limit doesn't run: Robin reschedules it with a backoff, as it does a
  job over one of its own limiters, and it never counts as failing. Its
  limits show on the dashboard's Limiters page. `requeue: {to:}` (another
  queue) isn't followed, which is logged, and both `requeue: {with:}`
  choices reschedule the job.
- sidekiq-limit_fetch: `Sidekiq::Queue["name"].limit=` (how many of the
  queue's jobs run at once, in every process) and `process_limit=` (in
  each), `:limits:` and `:process_limits:` in the server's config, set as
  it starts, and `pause_for_ms`, `busy` and `explain`, on Robin's
  limiters. A worker doesn't fetch from a queue at its limit
  (`Sidekiq::LimitFetch::Global::Selector.acquire` picks the queues, and
  apps may prepend to it), and a job fetched over one all the same is
  rescheduled with a backoff, never counting as failing. Limits are kept
  where the gem keeps them in Redis, so they carry over. Blocking queues
  (`:blocking:`, `Queue#block`) aren't followed, which is logged, and a
  process that dies holds its slots of a queue's limit for 15 minutes.

### Coming from Sidekiq 7 (or 6.5)

Robin needs Ruby 3.3 or later, so upgrade Ruby first if your app runs an
older one. Then tell robin-compat which Sidekiq your app was written for,
in an initializer every process loads (web servers and consoles push
jobs too, not just the `sidekiq` processes):

```ruby
# config/initializers/sidekiq.rb
Sidekiq.compatible_with = "7.2"
```

It takes any version from 6.5 to 8.1 ("7.2.4" works too) and decides
what depends on it:

- Before 8.0, jobs record their times (`created_at`, `enqueued_at`,
  `failed_at` and `retried_at`) in epoch seconds rather than
  milliseconds, and Active Job jobs name Sidekiq 7's wrapper class
  (`ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper`), so Sidekiq 7
  can run and show Robin's jobs if you go back. Pro's StatsD metrics
  have no `sidekiq.` prefix, as in Pro 7 (which leaves it to the client's
  `namespace`).
- Before 7.3, a Hash of arguments in a sidekiq-scheduler schedule has its
  keys symbolized, as sidekiq-scheduler 5 does with Active Support.
- Before 7.0, a job pushed with arguments that aren't JSON-native (a
  `Time`, a Symbol) logs a warning and is pushed, as Sidekiq 6.5 does by
  default, rather than raising. `Sidekiq.strict_args!` after it turns
  the check back on.
- Before 7.1, `push_bulk` returns only the jids of the jobs it pushed, as
  Sidekiq 7.0 does, not a `nil` for each job middleware stopped. And a
  testing mode set without a block (`Sidekiq::Testing.fake!`) inside
  another mode's block holds for the rest of that block, as with
  Sidekiq's one mode then, rather than setting the global mode under it.

The forms Sidekiq 8 dropped work whatever the version: error handlers
with two parameters, `Sidekiq::Work` read as a Hash, and nested testing
modes. So do Sidekiq 6.5's settings on the module, which Sidekiq 7 moved
to the configuration `configure_server` yields: `Sidekiq.options`,
`Sidekiq[:concurrency]`, `Sidekiq.server_middleware`,
`Sidekiq.default_worker_options`, `Sidekiq.error_handlers` and the rest.
For an app written for 6.5, `Sidekiq.redis` yields a redis-rb client
(`Redis`), as Sidekiq 6.5's did, with its replies (`true` or `false` from
`sismember` and `set(nx: true)`) and its errors (`Redis::CommandError`),
so keep the redis gem in the Gemfile, or add it if the Gemfile doesn't
list it: Sidekiq 6.5 depends on it, so an app on 6.5 may use `Redis`
without ever having listed it. A `namespace` in its redis options
(with the redis-namespace gem) works as it did in 6.5: Robin's keys go
under it, and `Sidekiq.redis` yields a `Redis::Namespace`.

### 2. Deploy

1. Stop your Sidekiq processes as you normally do (`TERM`) and let them
   exit: Sidekiq pushes the jobs they were running back to their queues.
2. Deploy.
3. Start Robin with the same command (`bundle exec sidekiq -C
   config/sidekiq.yml`, or `sidekiqswarm` with Enterprise). Your Procfile,
   systemd unit or Kubernetes manifest doesn't change.

Robin picks up where Sidekiq left off: enqueued jobs, scheduled jobs,
retries and dead jobs, paused queues, and the processed and failed
totals and their history. Run Sidekiq and Robin one after the other,
not side by side.

Robin keeps Sidekiq's data formats, so you can also go back: stop Robin,
deploy Sidekiq again, and Sidekiq picks up the same way (the interop tests
check this with the real Sidekiq). Active Job jobs name Sidekiq's wrapper
class for this reason. Features Sidekiq doesn't have, such as Robin's
encrypted or debounced jobs, are of course lost on Sidekiq.

### 3. That's it

Your app runs on Robin. Its dashboard is where Sidekiq's was, and the
processes show up in it (and in Sidekiq's own API, which reads the same
records) as they did before.

## What carries over, and what doesn't

These stay where Sidekiq keeps them, and Robin uses them as they are:
queues, the schedule, retry and dead sets, the paused queues, the job
totals, and process records. Each job keeps its arguments, retry count,
error details and backtrace.

State that Sidekiq Pro and Enterprise keep in their own formats doesn't
carry over:

- **Batches in progress.** Their jobs still run, but their callbacks won't
  fire. Let running batches finish before switching.
- **Unique job locks.** A duplicate of a job pushed just before the switch
  may be accepted once.
- **Rate limiter counts** start from zero.
- **Periodic jobs** are registered again from your configuration; their
  past runs aren't shown.
- **Encrypted jobs** (Enterprise) can't be decrypted by Robin, which
  encrypts differently. Let them finish before switching.
- **Historical metrics** charts, and the deploy marks on them, start
  fresh.
- **Jobs held by a crashed Sidekiq Pro process** (super_fetch) aren't
  recovered by Robin. Stop Sidekiq cleanly, or let Sidekiq Pro recover
  them before switching.

## Differences you might notice

- **Robin's dashboard** replaces Sidekiq's. Extensions written for
  Sidekiq's web UI (`Sidekiq::Web.register`) don't load on it; Robin logs
  a warning and carries on. Robin's own extension API is
  `Robin::Web.register`.
- **Fetching is always reliable.** Jobs a crashed process was running are
  put back on their queues, without Sidekiq Pro's `super_fetch!` or
  gitlab-sidekiq-fetcher (whose `setup_reliable_fetch!` changes nothing,
  so drop the gem and keep the call or remove it).
- **A fetch class** (`config[:fetch_class]`, a `Sidekiq::BasicFetch`
  subclass) chooses the queues each fetch takes from, with its
  `queues_cmd`, but Robin fetches the jobs itself, so a `retrieve_work`
  of its own isn't called (Robin logs a warning). Jobs a fetch already
  took for the capsule's other workers still run. A fetch class that
  isn't a `BasicFetch` is ignored, with a warning.
- **`log_level`** sets the level of a job's start and done lines, not the
  logger's level while the job runs.
- **Deploy marks.** A label marked in the last hour isn't marked again
  (Sidekiq's window is a minute), and marks are kept as long as Robin's
  hourly metrics rather than for 90 days.
- **Environment variables.** `RAILS_ENV` is checked before `APP_ENV`;
  Sidekiq checks `APP_ENV` first.
- **sidekiq-cron jobs** aren't shown on Robin's dashboard, which has no
  page for them (`require "sidekiq/cron/web"` logs a warning). Only Robin's
  leader polls for them, where sidekiq-cron polls on every process, so
  `cron_poll_process_count` is accepted and ignored. Schedules are read by
  Robin's cron parser, which takes fugit's additions to cron syntax as
  well (`MON#2`, `FRI#L`, `-2` and `TUE%2`).
- **sidekiq-unique-jobs' locks** aren't shown on Robin's dashboard
  either (`require "sidekiq_unique_jobs/web"` logs a warning).
- **sidekiq-scheduler jobs** aren't shown on Robin's dashboard either
  (`require "sidekiq-scheduler/web"` logs a warning). Only Robin's leader
  pushes them, so `every`, `interval` and `in` jobs run once across your
  processes, where sidekiq-scheduler runs them once on each. `every` and
  `interval` jobs run at the multiples of their interval since the Unix
  epoch (`every: "15m"` at :00, :15, :30 and :45), not counting from when
  a process started, so their `first_in` and `first_at` options are
  ignored. `in` counts from when the leader started. `at` times are read
  with `Time.parse` (Chronic's phrases aren't). `listened_queues_only`
  pushes the jobs whose queue some live process takes.
  `rufus_scheduler_options` are accepted and ignored.

Retries follow Sidekiq's rules: up to 25 by default, `count ** 4 + 15`
seconds apart plus jitter, and `sidekiq_retry_in` counts from 0.

## What you get

Everything Robin does, including these built-in features: reliable fetch
with crash recovery, batches, rate limiters, unique, debounced, expiring
and encrypted jobs, periodic jobs, iterable jobs, progress and
cancellation, a live dashboard, metrics, OpenTelemetry tracing, and swarm
mode with rolling restarts. On the same machine, Robin runs about 5
times as many jobs per second as Sidekiq, and about 6 times as many with
a millisecond of network latency; scheduled jobs and retries coming due
reach their queues about 60 times as fast, and a crash loses no jobs
([benchmarks](https://github.com/sferik/robin/blob/main/bench/RESULTS.md)).

Once you're on Robin, you can move to its own names whenever you like
(`include Robin::Job`, `robin_options`, `Robin.configure_server`): both
work side by side.

## Testing robin-compat

[TESTED_APPS.md](TESTED_APPS.md) lists the open-source apps whose test
suites robin-compat runs as the real Sidekiq does, and where they differ.

```sh
bundle exec rake test
```

The interop tests run the real Sidekiq gem (from `test/interop/Gemfile`)
against the same Redis as Robin: Robin runs what Sidekiq pushed,
scheduled, retried and killed; Sidekiq's API reads what Robin wrote and
acts on it; and Sidekiq runs what Robin pushed. They need a database
they may flush:

```sh
ROBIN_INTEROP_REDIS_URL=redis://127.0.0.1:6379/10 bundle exec ruby -Itest -Ilib test/interop_test.rb
```

They run Sidekiq 8.1, or with `ROBIN_INTEROP_GEMFILE` set to
`test/interop/sidekiq-8.0/Gemfile` (or `sidekiq-7.3`, `sidekiq-7.2`,
`sidekiq-7.1`, `sidekiq-7.0` or `sidekiq-6.5`), that version, with robin-compat set to
follow it. Install those gems first, with `BUNDLE_GEMFILE` set to the
same Gemfile and `bundle install`.
