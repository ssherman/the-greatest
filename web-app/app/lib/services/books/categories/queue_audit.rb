# frozen_string_literal: true

module Services
  module Books
    module Categories
      # Feeds the label audit: every ranked book, best rank first, goes once to the
      # books.categories enrichment queue (reason `audit`), where an agent checks each
      # category the book holds. Tops the queue up to `waiting` open audit rows, so it
      # never floods the queue or holds back the queues worked after it.
      #
      # Audited means a researched answer under the prompt that asks for wrong
      # categories (version 3), whatever queued it, or an audit row of any status.
      class QueueAudit
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        WAITING = 1_000
        FIRST_VERSION = 3

        def self.call(waiting: WAITING)
          open_rows = ::EnrichmentRequest.for_kind(ResearchQueue::KIND).open.where(reason: ResearchQueue::AUDIT).count
          room = waiting - open_rows
          queued = 0
          if room.positive?
            ids = remaining.limit(room).pluck(:item_id)
            books = ::Books::Book.where(id: ids).index_by(&:id)
            ids.each { |id| queued += 1 if books[id] && ResearchQueue.enqueue(books[id], reason: ResearchQueue::AUDIT) }
          end
          Result.new(success?: true, data: {queued: queued, remaining: remaining.count}, errors: [])
        end

        # Ranked rows of the default primary ranking whose book is not audited yet.
        def self.remaining
          book = "ranked_items.item_id"
          asked = ::EnrichmentRequest.for_kind(ResearchQueue::KIND).where(enrichable_type: "Books::Book")
            .where("enrichment_requests.enrichable_id = #{book}")
            .where("reason = ? OR status IN (?)", ResearchQueue::AUDIT, ::EnrichmentRequest.statuses.values_at("claimed", "submitted"))
          answered = ::Enrichment.where(enrichable_type: "Books::Book", kind: ResearchQueue::KIND, mode: :agent)
            .where.not(outcome: :failed).where("enrichments.enrichable_id = #{book}")
            .where("(enrichments.facts->>'prompt_version')::int >= ?", FIRST_VERSION)
          ::RankedItem.where(item_type: "Books::Book", ranking_configuration_id: ::Books::RankingConfiguration.default_primary&.id)
            .where.not(rank: nil)
            .where("EXISTS (SELECT 1 FROM books_books b WHERE b.id = #{book} AND b.provisional = FALSE AND btrim(COALESCE(b.title, '')) <> '')")
            .where("NOT EXISTS (#{asked.select("1").to_sql})").where("NOT EXISTS (#{answered.select("1").to_sql})")
            .order(:rank, :item_id)
        end
        private_class_method :remaining
      end
    end
  end
end
