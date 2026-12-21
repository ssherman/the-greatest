# frozen_string_literal: true

# Member Goodreads imports (Goodreads import spec §4, §10). Rails config, not
# an admin UI.
Rails.application.config.x.goodreads_imports = ActiveSupport::OrderedOptions.new.merge(
  # The largest legacy upload was 8.1 MB.
  max_file_bytes: 10.megabytes,
  # Imports a user may start in any 24 hours.
  daily_limit: 3,
  # A finished member import's books are approved by the run itself, with no
  # reviewer, when Goodreads confirmed them; the rest wait for an admin.
  auto_approve: true,
  # One email per finished or failed member import.
  notify_to: "contact@thegreatestbooks.org",
  # An import in progress that has made no progress for this long is flagged
  # stuck on the admin page and can be run again. One waiting for Goodreads or
  # for a retry it has scheduled is not stuck, however quiet it is.
  stuck_after: 2.hours.to_i,
  # A run in parsing, resolving or writing whose import has not been touched
  # for this long is taken as a failed run (RecoverImports): a crash or a lost
  # job stopped it. It counts like any failed run (run_retry_delays below, and
  # the fourth time in a row fails the import), and taking the import adds one
  # to its run_number, so the quiet run, if it wakes, cannot move the import on,
  # queue a run or send the email (it may still finish the edition it was on). A run
  # touches its import only between editions and between save batches, and one edition can wait on a
  # hung AI call for about 30 minutes (the OpenAI client's 600 s timeout,
  # retried twice), and can make two in a row (the finder's own, then the
  # author list check), so this sits well above 60 and below stuck_after. A
  # slower edition would see its run taken over, and it would then count a
  # failure it did not have.
  recover_after: 90.minutes.to_i,
  # Pages one import may have in the fetch line at once, so a big import does
  # not crowd out every other member's.
  lookups_in_line: 50,
  # Failed lookups of one row before it is given up as unchecked.
  lookup_failure_limit: 3,
  # Waits before each retry of a row whose match failed.
  match_retry_delays: [10.minutes, 2.hours, 22.hours].map(&:to_i),
  # Waits before each retry of a run that failed.
  run_retry_delays: [10.minutes, 1.hour, 6.hours].map(&:to_i),
  # Goodreads answers an import must have before it may decide Goodreads does
  # not know its file...
  stop_after_answers: 25,
  # ...and the share of those answers that were misses at which it stops
  # asking.
  stop_miss_share: 0.8,
  # Books an import must have tried (matched, settled or waiting on Goodreads)
  # before that rule may stop it, unless every book of the file is tried
  # already: the matches of a real library may come after its dead pages.
  stop_after_tried: 200,
  # How long one run works before handing the import back to the queue.
  run_slice: 5.minutes.to_i,
  # A resolving import saves the books it has settled into the member's
  # library once this many editions have been settled since the last save...
  save_after_editions: 25,
  # ...or once this long has passed since the last save, whichever comes
  # first, so a slow import still shows its library filling in.
  save_after: 10.seconds.to_i,
  # The most books one save writes, so no save holds the member's lock for
  # long and a restart loses little.
  save_books: 100
)
