# frozen_string_literal: true

# Runs one Goodreads import (Services::Books::GoodreadsImports::RunImport).
# The import keeps its state on its own row, so a failed run is retried from
# there, not by Sidekiq: RunImport queues the next run itself, for a delay
# (perform_in), and the recovery sweep queues one if that job was lost.
#
# Every job carries the import's run_number as it was when the job was pushed,
# and a claim only works while the import still has that number and adds one
# (RunImport). So of any number of jobs for the same import (the sweep pushes
# again while the first still waits in a busy queue; a deploy pushes an old job
# back) only one claims, and a job that wakes up after its run was taken away
# claims nothing. A job with no number (queued before this was added, or by a
# caller that does not know it) takes the import as it is now.
#
# A deploy stops Sidekiq mid-run and pushes this job back onto the queue, but
# the pushed-back copy carries the old number and so cannot claim. A shutdown
# therefore hands the import back as queued (only if this run still holds it)
# with a retry time that is already due, and pushes a job with the number the
# run held, before letting Sidekiq::Shutdown through, as
# RankingConfigurations::RefreshJob does. If that push is lost, the sweep finds
# the import by its retry time, as it finds any queued import whose retry time
# has passed. Every phase is safe to run again.
class Books::Goodreads::RunImportJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: false

  # The statuses only a running RunImport holds.
  HANDED_BACK = %w[parsing resolving writing].freeze

  # The one way to queue a run, so no caller can forget the number. The number
  # is the import's current one unless the caller knows it (it just changed
  # it); delay is seconds, for a retry.
  def self.push(import_id, run_number: nil, delay: nil)
    run_number ||= ::Books::GoodreadsImport.where(id: import_id).pick(:run_number)
    delay ? perform_in(delay, import_id, run_number) : perform_async(import_id, run_number)
  end

  def perform(import_id, run_number = nil)
    import = ::Books::GoodreadsImport.find_by(id: import_id)
    return if import.nil?

    run = ::Services::Books::GoodreadsImports::RunImport.new(import: import, run_number: run_number)
    run.call
  rescue ::Sidekiq::Shutdown
    hand_back(import_id, run&.held_number)
    raise
  end

  private

  def hand_back(import_id, held)
    return if held.nil?

    now = Time.current
    handed = ::Books::GoodreadsImport.where(id: import_id, status: HANDED_BACK, run_number: held)
      .update_all(status: ::Books::GoodreadsImport.statuses[:queued], retry_at: now, updated_at: now)
    self.class.push(import_id, run_number: held) if handed == 1
  rescue => e
    Rails.logger.error("#{self.class.name}: could not hand back Goodreads import #{import_id} at shutdown: #{e.class}: #{e.message}")
  end
end
