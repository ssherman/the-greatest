require "test_helper"

class Books::CategoryAuditJobTest < ActiveSupport::TestCase
  test "tops the queue up with unchecked ranked books, best rank first, each once" do
    books = [900_001, 900_002, 900_003].map do |rank|
      Books::Book.create!(title: "Audit #{rank}").tap { |book| RankedItem.create!(item: book, ranking_configuration: ranking_configurations(:books_global), rank: rank, score: 1) }
    end
    RankedItem.where(item_type: "Books::Book", ranking_configuration: ranking_configurations(:books_global)).where("rank < 900000").delete_all
    queued = -> { EnrichmentRequest.where(kind: "books.categories", reason: "audit").order(:priority).pluck(:enrichable_id) }

    2.times { Books::CategoryAuditJob.new.perform(2) }
    assert_equal books.first(2).map(&:id), queued.call

    EnrichmentRequest.where(enrichable: books.first).update_all(status: :done)
    2.times { Books::CategoryAuditJob.new.perform(2) }
    assert_equal books.map(&:id), queued.call
  end
end
