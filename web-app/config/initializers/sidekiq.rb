# frozen_string_literal: true

require "sidekiq"
require "sidekiq-cron"
# Sidekiq::Queue, ScheduledSet and RetrySet (used by Services::Books::Authors::QueuedChain
# and its test) live here, not in the base "sidekiq" require. Initializers run on every
# boot regardless of eager_load, so this is available in dev/test even though app/lib is
# autoloaded lazily there.
require "sidekiq/api"

Sidekiq.configure_server do |config|
  config.redis = {url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0")}

  # Configure serial processing capsule
  # This ensures jobs requiring serial processing (like API rate limiting) run one at a time
  config.capsule("serial") do |cap|
    cap.concurrency = 1
    cap.queues = %w[serial_priority serial]
  end

  # Goodreads page fetches, one at a time across the app (production runs one
  # Sidekiq process), paced by Books::Goodreads::FetchGate.
  config.capsule("goodreads_fetch") do |cap|
    cap.concurrency = 1
    cap.queues = %w[goodreads_fetch_priority goodreads_fetch]
  end

  # Publisher intake page fetches, one at a time, paced by the intake's own gate.
  config.capsule("publisher_fetch") do |cap|
    cap.concurrency = 1
    cap.queues = %w[publisher_fetch]
  end

  # Evidence gathering (Wikidata, Wikipedia, WorldCat), one step at a time. Every
  # Wikimedia request shares a 1 request/second pace, so steps running in parallel
  # lose their slot, give up and restart from scratch. A single file lane lets each
  # one finish (Services::Books::Evidence::Gather waits longer for a slot here).
  config.capsule("evidence") do |cap|
    cap.concurrency = 1
    cap.queues = %w[evidence]
  end

  # Bookshop.org stock checks, one at a time: holds at most one of the page fetcher's two browsers.
  config.capsule("bookshop_check") do |cap|
    cap.concurrency = 1
    cap.queues = %w[bookshop_check]
  end

  # Amazon refresh of already-enriched books, one at a time, paced by its own limiter
  # so the import jobs keep the rest of the Creators API quota.
  config.capsule("amazon_refresh") do |cap|
    cap.concurrency = 1
    cap.queues = %w[amazon_refresh]
  end

  # Cover sweep jobs (edition walk, Goodreads cover download), one at a time, so the
  # sweep's downloads never take threads from members' jobs and stay off goodreads_fetch.
  config.capsule("book_covers") do |cap|
    cap.concurrency = 1
    cap.queues = %w[book_covers]
  end

  # Author duplicate checks: each is one AI call over an author's whole book list, so four at a time.
  config.capsule("author_duplicates") do |cap|
    cap.concurrency = 4
    cap.queues = %w[author_duplicates]
  end

  # Load cron jobs
  schedule_file = "config/schedule.yml"

  if File.exist?(schedule_file)
    Sidekiq::Cron::Job.load_from_hash YAML.load_file(schedule_file)
  end
end

Sidekiq.configure_client do |config|
  config.redis = {url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0")}
end

if Rails.env.test?
  # Sidekiq logs "connecting to Redis" at INFO on every client connection, which in
  # the test environment means one line per parallel worker (24+) on every run.
  Sidekiq.configure_client do |config|
    config.logger.level = Logger::WARN
  end
end
