# Apps robin-compat is tested against

Each app below ran its own test suite twice, from the same checkout:
once on the real Sidekiq, and once on robin-compat, with `sidekiq`
replaced by `robin-compat` in its Gemfile as the README describes (and
gems that depend on the real Sidekiq, such as sentry-sidekiq, removed or
vendored without that dependency). The two runs are compared test by
test. A test that fails on both, or that fails on one run and passes when
run again, isn't counted as a difference.

Apps are listed largest first, by their lines of Ruby outside tests,
migrations and vendored code (blank lines and comments not counted).

The results are for the robin-compat of their date. Where a run found a
gap, robin-compat was fixed and the app run again, and the results below
are the final ones.

## Same results as Sidekiq

| App | Ruby lines | Its stack | Real Sidekiq | robin-compat | Tested |
|---|--:|---|---|---|---|
| [GitLab](https://github.com/gitlabhq/gitlabhq) | 714k | Rails 8.0, Sidekiq 7.3 (vendored), sidekiq-cron, gitlab-sidekiq-fetcher, sentry-sidekiq | 2,542 examples, 89 failures (its Sidekiq specs, see below) | the same | 2026-12-03 |
| [Discourse](https://github.com/discourse/discourse) | 458k | Sidekiq 7.3, mini_scheduler | 32,831 examples, 71 failures | the same in the 32 spec files that differed at first (see below) | 2026-11-26 |
| [Sure](https://github.com/we-promise/sure) | 165k | Sidekiq 8.0, sidekiq-cron | 19,075 runs, 3 failures | the same | 2026-11-25 |
| [Forem](https://github.com/forem/forem) | 105k | Ruby 3.3, Sidekiq 6.5, sidekiq-cron, sidekiq-throttled, sidekiq-unique-jobs | 17,725 passed, 9 failed | the same | 2026-11-29 |
| [Chatwoot](https://github.com/chatwoot/chatwoot) | 84k | Sidekiq 7.3, sidekiq-cron | 8,146 examples, 1 failure | the same | 2026-11-25 |
| [Bike Index](https://github.com/bikeindex/bike_index) | 64k | Ruby 4.0, Rails 8.1, Sidekiq 8.1, sidekiq-failures, sidekiq-logstash, rspec-sidekiq | 9,516 examples, 6 failures | the same, apart from flaky tests | 2026-12-03 |
| [HCB](https://github.com/hackclub/hcb) | 62k | Sidekiq 8.1, sidekiq-cron | 3 failures | the same, apart from flaky tests | 2026-11-26 |
| [Dawarich](https://github.com/Freika/dawarich) | 61k | Sidekiq 8.1, sidekiq-cron, sidekiq-limit_fetch | 20 failures | no failures of robin-compat's own (see below) | 2026-11-26 |
| [Mastodon](https://github.com/mastodon/mastodon) | 59k | Sidekiq 8.1, sidekiq-scheduler, sidekiq-unique-jobs, sidekiq-bulk | 8,009 examples, 7 failures | the same | 2026-11-25 |
| [Open Food Network](https://github.com/openfoodfoundation/openfoodnetwork) | 43k | Sidekiq 7.3, sidekiq-scheduler | 7,103 examples, and 1,336 browser specs | the same, apart from browser flakes | 2026-11-26 |
| [DfE Register trainee teachers](https://github.com/DFE-Digital/register-trainee-teachers) | 41k | Ruby 4.0, Rails 8.1, Sidekiq 6.5, sidekiq-cron | 7,643 examples, 15 failures | the same | 2026-12-02 |
| [Coursemology](https://github.com/Coursemology/coursemology2) | 41k | Ruby 3.3, Rails 8.1, Sidekiq 7.3, sidekiq-cron | 973 examples, 0 failures (its job specs, see below) | the same | 2026-12-03 |
| [Exercism](https://github.com/exercism/website) | 40k | Ruby 4.0, Rails 7.2, Sidekiq 7.3, sidekiq-scheduler, sidekiq-failures | 5,700 runs, 3 errors (its browser tests weren't run) | the same | 2026-12-03 |
| [Alaveteli](https://github.com/mysociety/alaveteli) | 37k | Sidekiq 6.5, sidekiq-limit_fetch | 10,193 examples, 89 failures | the same, apart from date specs run across midnight | 2026-12-03 |
| [Loomio](https://github.com/loomio/loomio) | 30k | Ruby 4.0, Rails 8.0, Sidekiq 7.3, sentry-sidekiq | 1,332 runs, 0 failures | the same | 2026-12-03 |
| [Claim for Crown Court Defence](https://github.com/ministryofjustice/Claim-for-Crown-Court-Defence) | 28k | Ruby 3.4, Rails 8.1, Sidekiq 8.0, sidekiq-scheduler, sidekiq-failures, sentry-sidekiq | 12,324 examples, 3 failures | the same | 2026-12-03 |
| [Kitsu](https://github.com/hummingbird-me/kitsu-server) | 24k | Ruby 3.4, Rails 8.1, Sidekiq 7.3, sidekiq-scheduler, sidekiq-debounce, sentry-sidekiq, rspec-sidekiq | 1,693 examples, 2 failures | the same | 2026-12-04 |
| [Feedbin](https://github.com/feedbin/feedbin) | 24k | Sidekiq 8.0 | 1,972 runs, 1 failure, and 51 system tests | the same | 2026-11-26 |
| [DfE Teaching Vacancies](https://github.com/DFE-Digital/teaching-vacancies) | 23k | Ruby 4.0, Rails 8.0, Sidekiq 6.5, sidekiq-cron, sidekiq-limit_fetch | 4,826 examples, 81 failures | the same, apart from browser flakes | 2026-12-02 |
| [DocuSeal](https://github.com/docusealco/docuseal) | 20k | Sidekiq 8.1 | 247 examples, 0 failures | the same | 2026-11-26 |
| [Avalon](https://github.com/avalonmediasystem/avalon) | 18k | Ruby 4.0, Rails 8.0, Sidekiq 6.5, sidekiq-cron, activejob-uniqueness | 1,363 examples, 44 failures (its job specs, see below) | the same, and its jobs run on its job server | 2026-12-05 |
| [diaspora\*](https://github.com/diaspora/diaspora) | 16k | Ruby 3.3, Rails 6.1, Sidekiq 7.3, sidekiq-cron | 4,074 examples, 0 failures | the same | 2026-11-26 |
| [Manyfold](https://github.com/manyfold3d/manyfold) | 15k | Sidekiq 8.1, sidekiq-cron, gitlab-sidekiq-fetcher | 2,589 examples, 1 failure | the same, and its worker runs | 2026-12-02 |
| [GOV.UK Content Publisher](https://github.com/alphagov/content-publisher) | 9k | Sidekiq 6.5, govuk_sidekiq | 1,547 examples, 14 failures | 12 failures, none of them robin-compat's | 2026-11-29 |
| [PlanningAlerts](https://github.com/openaustralia/planningalerts) | 8k | Ruby 3.3, Rails 7.2, Sidekiq 7.3, sidekiq-cron, sentry-sidekiq | 1,534 examples, 0 failures | 1,534 examples, 0 failures | 2026-12-05 |
| [GOV.UK search-api](https://github.com/alphagov/search-api) | 7k | Sidekiq 8.1, sidekiq-limit_fetch, govuk_sidekiq, sentry-sidekiq | 1,078 examples, 0 failures | the same | 2026-12-03 |
| [GOV.UK Signon](https://github.com/alphagov/signon) | 6k | Sidekiq 8.1, govuk_sidekiq | 1,989 runs, 0 failures | the same | 2026-12-02 |
| [GOV.UK email-alert-api](https://github.com/alphagov/email-alert-api) | 4k | Sidekiq 8.1, sidekiq-scheduler, govuk_sidekiq | 804 examples, 10 failures | the same | 2026-12-03 |
| [Octobox](https://github.com/octobox/octobox) | 4k | Ruby 4.0, Rails 8.1, Sidekiq 8.1, sidekiq-scheduler, sidekiq-unique-jobs, sidekiq-status | 811 runs, 3 failures | the same | 2026-12-04 |
| [The Odin Project](https://github.com/TheOdinProject/theodinproject) | 4k | Ruby 3.4, Rails 8.1, Sidekiq 8.1, sidekiq-cron, sentry-sidekiq | 811 examples, 0 failures | the same | 2026-12-04 |
| [TimeOverflow](https://github.com/coopdevs/timeoverflow) | 3k | Ruby 3.3, Rails 7.2, Sidekiq 6.5, sidekiq-cron | 371 examples, 0 failures | the same | 2026-12-04 |
| [CodeTriage](https://github.com/codetriage/CodeTriage) | 3k | Ruby 4.0, Sidekiq 8.1 | 222 runs, 0 failures | the same, and its worker runs | 2026-12-02 |
| [GOV.UK Asset Manager](https://github.com/alphagov/asset-manager) | 1k | Sidekiq 8.1, sidekiq-scheduler, sidekiq-unique-jobs, govuk_sidekiq, rspec-sidekiq | 617 examples, 0 failures | the same | 2026-12-03 |
| [GOV.UK link-checker-api](https://github.com/alphagov/link-checker-api) | 1k | Sidekiq 8.1, sidekiq-scheduler, sidekiq-unique-jobs, govuk_sidekiq, rspec-sidekiq | 192 examples, 0 failures | the same | 2026-12-03 |

Dawarich's other failures on robin-compat come from tests that fail only
when run in parallel, the app's DNS test stub (which doesn't take the
`timeout:` keyword Robin passes), sidekiq-limit_fetch internals, a log
message's wording, and yabeda-sidekiq, which had to go as it depends on
the real Sidekiq. Discourse's full suite wasn't run again after the
fixes it led to: every difference in the first run was in those 32
files.

The DfE apps and Loomio have since moved to Solid Queue, so they ran at
their last commits with Sidekiq (Register trainee teachers at 112755d0c,
Teaching Vacancies at 7369f959e, Apply for teacher training at
0c3379a4e7 and Loomio at 2b255d242). The DfE apps were set up for
Sidekiq 6.5 as the README describes (`Sidekiq.compatible_with = "6.5"`,
and the gems they had only through Sidekiq or a gem that depends on it:
redis, and Apply's request_store).

## Close, with known differences

| App | Ruby lines | Its stack | Real Sidekiq | robin-compat | Tested |
|---|--:|---|---|---|---|
| [Gumroad](https://github.com/antiwork/gumroad) | 162k | Ruby 3.4, Rails 8.1, Sidekiq 7.3, Sidekiq Pro, sidekiq-cron, sidekiq-unique-jobs, rspec-sidekiq | 14,036 examples, 8 failures (its Sidekiq specs, see below) | 11 more | 2026-12-03 |
| [Lago](https://github.com/getlago/lago-api) | 153k | Ruby 4.0, Rails 8.1, Sidekiq 7.3, sidekiq-throttled, activejob-uniqueness, sentry-sidekiq | 45,590 examples, 29 failures | 9 more | 2026-12-03 |
| [DfE Apply for teacher training](https://github.com/DFE-Digital/apply-for-teacher-training) | 82k | Ruby 4.0, Rails 8.1, Sidekiq 6.5, sentry-sidekiq, yabeda-sidekiq, request_store-sidekiq | 12,083 examples, 99 failures | 1 more, apart from flaky tests | 2026-12-03 |
| [GOV.UK Whitehall](https://github.com/alphagov/whitehall) | 31k | Sidekiq 8.1, sidekiq-scheduler, govuk_sidekiq | 7,599 runs, 1 failure | 2 failures | 2026-12-02 |
| [Zooniverse Panoptes](https://github.com/zooniverse/panoptes) | 16k | Ruby 3.3, Rails 7.2, Sidekiq 6.0, sidekiq-cron, sidekiq-unique-jobs, sidekiq-congestion, sidekiq-grouping | 4,916 examples, 1 failure | 1 more | 2026-12-04 |
| [ScholarSphere](https://github.com/psu-libraries/scholarsphere) | 12k | Ruby 3.4, Rails 8.1, Sidekiq 8.1 | 4,036 examples, 3 failures | 1 more | 2026-12-05 |
| [GOV.UK Publishing API](https://github.com/alphagov/publishing-api) | 10k | Sidekiq 8.1, sidekiq-scheduler, sidekiq-unique-jobs, govuk_sidekiq | 3,045 examples, 0 failures | 10 failures | 2026-12-05 |
| [Ruby Toolbox](https://github.com/rubytoolbox/rubytoolbox) | 3k | Ruby 4.0, Rails 8.1, Sidekiq 8.1, sidekiq-scheduler, sidekiq-unique-jobs | 808 examples, 5 failures | 1 more | 2026-12-04 |

- **A frozen clock and the scheduled set** (Whitehall, 1 test): Sidekiq
  decides whether a job is for later from `Time.now`, which Timecop and
  Rails' `freeze_time` set. Robin decides from the system clock. So
  under a clock frozen in the past, `perform_at(1.day.from_now)` is in
  Sidekiq's scheduled set but on Robin's queue. Outside such tests the
  two agree.
- **Robin's dashboard without JavaScript** (Apply, Ruby Toolbox and
  ScholarSphere, 1 test each): their specs look for "Sidekiq" (Ruby
  Toolbox's in Sidekiq's `.navbar-brand`) on the page where they mount
  `Sidekiq::Web`, which Robin's dashboard draws with JavaScript.
- **A mocked Redis** (Panoptes, 1 test): its specs stub `Redis.new`
  with a MockRedis they empty before each example, which Sidekiq 6.0
  connects through. Robin connects with redis-client, so the ticks
  sidekiq-cron records as enqueued stay in Redis, and of two examples
  that check the same schedule under the same job name, the second finds
  its ticks taken.
- **sidekiq-throttled's internals** (Lago, 9 tests): its spec of a
  shared concurrency limit calls the strategy's `throttled?` and
  `finalize!` with a jid, as sidekiq-throttled's fetcher does, and reads
  the jids out of sidekiq-throttled's Redis keys. Robin's limiters keep
  their own keys, and take a job's slot as it runs.
- **sidekiq-unique-jobs' lock keys** (Gumroad, 11 tests): its specs
  build `SidekiqUniqueJobs::Key` from a job's digest and read the gem's
  lock hashes and their TTLs in Redis. Robin's locks are its own keys.
- **Sidekiq dashboard extensions and sidekiq-unique-jobs' internals**
  (Publishing API, 10 tests): its "Old Locks" dashboard page builds on
  sidekiq-unique-jobs' `Digests` and `Orphans::RubyReaper`, and Robin's
  dashboard doesn't take Sidekiq's extension pages (robin-compat warns
  about both as the app boots).

Octobox's sidekiq-status, Kitsu's sidekiq-debounce, sentry-sidekiq and
rspec-sidekiq, and The Odin Project's and PlanningAlerts' sentry-sidekiq
ran on robin-compat, vendored without their dependency on the real
Sidekiq. Panoptes' sidekiq-congestion and sidekiq-grouping ran on robin-compat
too. Panoptes, on Sidekiq 6.0, set `Sidekiq.compatible_with = "6.5"`,
robin-compat's lowest, and its robin-compat run kept the json gem at the
2.7.2 its Sidekiq run loads (Robin's `json >= 2.6` otherwise brings in
the newest, whose dropped `quirks_mode` Rails 7.2 still passes). Kitsu ran without Elasticsearch, which its 2 search specs
need (they fail on both runs). TimeOverflow, written for Ruby 3.2, ran
on Ruby 3.3, Robin's lowest. Kitsu, PlanningAlerts and TimeOverflow set
`Sidekiq.compatible_with` to their Sidekiq's version (7.3, 7.3 and 6.5).
ScholarSphere, written for Ruby 3.4.11, ran on Ruby 3.4.13, with its
Solr, Postgres and S3 (MinIO) in containers.

Coursemology ran its 73 spec files that run jobs or name Sidekiq,
without its feature specs (they need its Keycloak server). Its specs
drive Sidekiq's processor themselves, which they did on robin-compat's,
and its run on robin-compat set `Sidekiq.compatible_with = "7.3"`.
sentry-sidekiq (search-api, Claim for Crown Court Defence) and
sidekiq-logstash (Bike Index) ran too, without their dependency on the
real Sidekiq.

GitLab ran its 135 spec files that name Sidekiq, and those of its
worker concerns, without Gitaly (the specs that need it fail on both
runs). Its run on robin-compat set `Sidekiq.compatible_with = "7.3"`, as
the README describes for apps written for Sidekiq 7, and let through
the three checks that raise unless Sidekiq is exactly 7.3.9 (they guard
GitLab's patches of Sidekiq's internals). It needs robin 0.3.0, which
robin-compat 0.3.0 requires: GitLab's client middleware needs the job's
class as the push gave it, and stops pushes by returning false, which
robin 0.2.0 doesn't follow.

Avalon's specs run its jobs with Active Job's test adapter, so its run
took the 45 of its 163 spec files that enqueue or run jobs, with its
jobs and routing specs, after a full run on Sidekiq (2,870 examples,
11 hours, as Fedora fills): the 44 failures are those of the same files
in the full run. Its own job server (`bundle exec sidekiq`) then ran two
of its jobs, one scheduled, and a sidekiq-cron job, from the five cron
jobs its initializer creates, on Sidekiq and on robin-compat alike. It
set `Sidekiq.compatible_with = "6.5"`.

Gumroad ran the 497 of its 1,925 spec files that touch Sidekiq: those
under `spec/sidekiq` and `spec/jobs`, and any that name Sidekiq or push
a job. It installs Sidekiq Pro only with a license, so its run on
Sidekiq was without Pro, and its run on robin-compat took Pro's code
paths through robin-compat's stand-in.

## Not tested

| App | Why |
|---|---|
| [Public Lab plots2](https://github.com/publiclab/plots2) | It runs Ruby 2.7 and Rails 5.2, below Robin's Ruby 3.3 and Rails 6.1. |
| [Hyku](https://github.com/samvera/hyku) | It runs its jobs on GoodJob (its `.env` and every deploy set `HYRAX_ACTIVE_JOB_QUEUE=good_job`). Sidekiq is only its fallback, and there Sidekiq 7.3 refuses the `thread_safe:` Redis option its initializer passes. |
| [Lobsters](https://github.com/lobsters/lobsters) | It had the sidekiq gem in its Gemfile from 2023 to 2024 but never used it. |
| [Human Essentials](https://github.com/rubyforgood/human-essentials) | Its last commit with Sidekiq (2021) runs Ruby 2.7 and Sidekiq 6.3, below what Robin and robin-compat support. |
