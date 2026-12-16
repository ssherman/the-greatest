# frozen_string_literal: true

# Runs one Goodreads import (Services::Books::GoodreadsImports::RunImport).
# The import keeps its state on its own row, so a failed run is retried from
# there, not by Sidekiq: RunImport queues the next run itself, for a delay
# (perform_in), and the recovery sweep queues one if that job was lost.
#
# A deploy stops Sidekiq mid-run and pushes this job back onto the queue, but
# the pushed-back copy only claims an import from queued or verifying. So a
# shutdown hands the import back as queued (only if it is still in a phase a
# run holds) before letting Sidekiq::Shutdown through, as
# RankingConfigurations::RefreshJob does, with a retry time that is already
# due: if the pushed-back job is lost, the sweep finds it by that, as it finds
# any queued import whose retry time has passed. Every phase is safe to run
# again.
class Books::Goodreads::RunImportJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: false

  # The statuses only a running RunImport holds.
  HANDED_BACK = %w[parsing resolving writing].freeze

  def perform(import_id)
    import = ::Books::GoodreadsImport.find_by(id: import_id)
    return if import.nil?

    ::Services::Books::GoodreadsImports::RunImport.call(import: import)
  rescue ::Sidekiq::Shutdown
    ::Books::GoodreadsImport.where(id: import_id, status: HANDED_BACK)
      .update_all(status: ::Books::GoodreadsImport.statuses[:queued], retry_at: Time.current, updated_at: Time.current)
    raise
  end
end
