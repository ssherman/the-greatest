# frozen_string_literal: true

# Runs the duplicate check for one author. `queued_at` (epoch seconds) is when the scheduler queued
# it: an author checked since then is skipped, so a backlog does not pay for the same check twice.
# A failed check raises so Sidekiq retries it twice; the author stays due either way, and the scheduler
# tries again after 6 hours. While the failure brake is on the job returns at once and the author stays due.
class Books::AuthorDuplicates::CheckAuthorJob
  include Sidekiq::Job

  class CheckFailed < StandardError; end

  sidekiq_options queue: :author_duplicates, retry: 2

  def perform(author_id, queued_at)
    return if Services::Books::AuthorDuplicates::FailureBrake.on?

    author = ::Books::Author.find_by(id: author_id)
    return if author.nil?

    checked_at = author.duplicate_check&.checked_at
    return if checked_at && checked_at.to_f > queued_at.to_f

    result = Services::Books::AuthorDuplicates::CheckAuthor.call(author: author)
    raise CheckFailed, result.errors.join("; ") unless result.success?
  end
end
