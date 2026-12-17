# frozen_string_literal: true

# Daily. Raises the books Goodreads files as one work but that share no author as duplicate pairs.
# No AI judged these, so they go in as a rule's "medium". A pair already on the queue, whatever its
# state, is left alone, so a run does not count itself again. Does nothing unless the setting is on.
class Books::AuthorDuplicates::GoodreadsWorksJob
  include Sidekiq::Job

  REASON = "Both are editions of one Goodreads work, under different authors."

  def perform
    return unless Rails.configuration.x.author_duplicates.enabled

    groups = new_pairs.map { |pair| {ids: pair, confidence: "medium", reason: REASON} }
    Services::Books::AuthorDuplicates::RaisePairs.call(item_type: "Books::Book", groups: groups, decided_by: "rule")
  end

  private

  def new_pairs
    pairs = Services::Books::AuthorDuplicates::GoodreadsWorks.pairs_without_shared_author.map(&:minmax)
    known = ::DuplicateCandidate.where(item_type: "Books::Book", item_a_id: pairs.map(&:first)).pluck(:item_a_id, :item_b_id).to_set
    pairs.reject { |pair| known.include?(pair) }
  end
end
