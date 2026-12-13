# frozen_string_literal: true

# Runs one Goodreads import (Services::Books::GoodreadsImports::RunImport).
# The import keeps its state on its own row, so a failed run is retried by an
# admin, not by Sidekiq (spec §13).
#
# A deploy stops Sidekiq mid-run and pushes this job back onto the queue, but
# the pushed-back copy only claims an import from queued or verifying. So a
# shutdown hands the import back as queued (only if it is still in a phase a
# run holds) before letting Sidekiq::Shutdown through, as
# RankingConfigurations::RefreshJob does. Every phase is safe to run again.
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
      .update_all(status: ::Books::GoodreadsImport.statuses[:queued], updated_at: Time.current)
    raise
  end
end
