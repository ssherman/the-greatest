# frozen_string_literal: true

module Services
  module Books
    module QueueTypes
      # Books the cover sweep tried and could not finish: no usable cover (none,
      # or a small one a better image could replace), worked by an agent that
      # looks for the cover on the web. An answer is an image URL (attached
      # through Covers::Attach, so the size floor and the upgrade rules apply
      # as everywhere) or the id of another catalogue book this one duplicates.
      #
      # Order (lower first): books with no cover before upgradeable ones across
      # the whole scope, then rank (unranked ones by how many readers list
      # them), and within a tie a book with a title-only Goodreads lead first.
      class Cover < Services::EnrichmentQueue::Type
        extend BookScope

        VERSION = 1
        SMALL_COVER_OFFSET = 10_000_000
        USERS_CAP = 999_999
        SWEEP = "e.enrichable_type = 'Books::Book' AND e.enrichable_id = books_books.id " \
          "AND e.kind = 'books.cover' AND e.provider = 'sweep'"

        class << self
          def kind = "books.cover"

          def label = "Book cover"

          def version = VERSION

          def target_class = ::Books::Book

          def candidates(scope:)
            base_relation(scope: scope)
              .where(Services::Books::Covers::Rules.needs_cover_sql)
              .where("EXISTS (SELECT 1 FROM enrichments e WHERE #{SWEEP})")
          end

          def priority_sql
            "(#{small_sql}) * #{SMALL_COVER_OFFSET} + " \
              "(CASE WHEN ranked_items.rank IS NOT NULL THEN ranked_items.rank " \
              "ELSE #{UNRANKED_PRIORITY} + (#{USERS_CAP} - LEAST(books_books.user_list_users_count, #{USERS_CAP})) END) * 2 + " \
              "(CASE WHEN #{lead_sql} THEN 0 ELSE 1 END)"
          end

          def priority_for(book)
            rank = ::RankedItem.where(item_type: "Books::Book", item_id: book.id,
              ranking_configuration_id: ::Books::RankingConfiguration.default_primary&.id).pick(:rank)
            base = rank || (UNRANKED_PRIORITY + (USERS_CAP - [book.user_list_users_count, USERS_CAP].min))
            (book.images.primary.exists? ? SMALL_COVER_OFFSET : 0) + base * 2 + (latest_lead(book) ? 0 : 1)
          end

          def still_needed?(book)
            ::Books::Book.where(id: book.id).where(Services::Books::Covers::Rules.needs_cover_sql).exists?
          end

          def payload(book)
            sweep = latest_sweep(book)
            facts = sweep&.facts || {}
            {"book_id" => book.id, "title" => book.title, "subtitle" => book.subtitle,
             "authors" => book.book_authors.includes(:author).order(:position, :id).map { |ba| ba.author.name },
             "first_published_year" => book.first_published_year,
             "original_language" => book.original_language&.name, "countries" => book.countries.order(:id).pluck(:name),
             "identifiers" => book.identifiers.order(:id).map { |i| {"type" => i.identifier_type, "value" => i.value} },
             "edition_identifiers" => edition_identifiers(book),
             "url" => "#{::Api::Host.base_url(:books)}#{Rails.application.routes.url_helpers.book_path(book.slug)}",
             "goodreads_page" => goodreads_page(book, withhold_cover: sweep&.reason == "page_check_failed", page_check: facts["page_check"]),
             "sweep_reason" => sweep&.reason, "attempts" => facts["attempts"] || [], "lead" => lead_with_page_url(facts["lead"])}
          end

          def reference
            {"answer_schema" => answer_schema}
          end

          def answer_schema
            {
              "type" => "object",
              "additionalProperties" => false,
              "properties" => {
                "image_url" => {"type" => "string", "format" => "uri"},
                "source_page_url" => {"type" => "string", "format" => "uri"},
                "duplicate_of_book_id" => {"type" => "integer"}
              },
              "oneOf" => [
                {"required" => %w[image_url source_page_url], "not" => {"required" => ["duplicate_of_book_id"]}},
                {"required" => ["duplicate_of_book_id"], "not" => {"anyOf" => [{"required" => ["image_url"]}, {"required" => ["source_page_url"]}]}}
              ]
            }
          end

          def apply(request)
            book = request.enrichable
            answer = request.answer
            return apply_duplicate(request, book, answer["duplicate_of_book_id"]) if answer["duplicate_of_book_id"]

            apply_image(request, book, answer)
          end

          private

          # "Has a primary image": a candidate's primary image is always an upgradeable one.
          def small_sql
            "CASE WHEN EXISTS (SELECT 1 FROM images WHERE images.parent_type = 'Books::Book' " \
              "AND images.parent_id = books_books.id AND images.\"primary\" = TRUE) THEN 1 ELSE 0 END"
          end

          def lead_sql
            "COALESCE((SELECT jsonb_typeof(e.facts -> 'lead') = 'object' FROM enrichments e WHERE #{SWEEP} " \
              "ORDER BY e.created_at DESC, e.id DESC LIMIT 1), FALSE)"
          end

          def latest_sweep(book)
            book.enrichments.where(kind: Services::Books::Covers::Ledger::KIND, provider: "sweep").order(:created_at, :id).last
          end

          def latest_lead(book) = (latest_sweep(book)&.facts || {})["lead"].is_a?(Hash)

          # The page the sweep judged: the book's first numeric Goodreads id (as
          # Sweep::RunBook picks it). When the sweep's page check rejected it, its
          # cover is withheld: that page describes another book.
          def goodreads_page(book, withhold_cover:, page_check:)
            id = book.identifiers.where(identifier_type: :books_work_goodreads_id).order(:id).pluck(:value)
              .filter_map { |value| Integer(value, 10, exception: false) if value.match?(/\A\d{1,15}\z/) }.first
            page = id && ::Books::GoodreadsPage.outcome_found.find_by(goodreads_book_id: id)
            return nil unless page

            facts = page.attributes.slice("goodreads_book_id", "title", "authors", "format", "isbn10", "isbn13", "asin",
              "original_publication_year", "cover_url").merge("url" => goodreads_url(id))
            return facts unless withhold_cover

            facts.except("cover_url").merge("page_check" => page_check)
          end

          def goodreads_url(id) = "https://www.goodreads.com/book/show/#{id}"

          def lead_with_page_url(lead)
            return nil unless lead.is_a?(Hash)

            lead.merge("goodreads_page_url" => goodreads_url(lead["goodreads_book_id"]))
          end

          def edition_identifiers(book)
            book.editions.includes(:identifiers).order(:id).flat_map do |edition|
              edition.identifiers.sort_by(&:id).map do |i|
                {"edition_id" => edition.id, "binding" => edition.book_binding, "type" => i.identifier_type, "value" => i.value}
              end
            end
          end

          def apply_image(request, book, answer)
            result = Services::Books::Covers::Attach.call(target: book, source: "agent", url: answer["image_url"],
              metadata: {"source_page_url" => answer["source_page_url"]})
            outcome, reason = result.data.values_at(:outcome, :reason)
            row = Services::Books::Covers::Ledger.record(
              book: book, mode: :agent, provider: "agent", outcome: ledger_outcome(outcome), reason: reason || ((outcome == :applied) ? "agent" : nil),
              facts: {"queue_request_id" => request.id, "image_url" => answer["image_url"], "source_page_url" => answer["source_page_url"],
                      "width" => result.data[:width], "height" => result.data[:height]},
              citations: request.sources.uniq, error: (outcome == :failed) ? reason : nil
            )
            if %i[refused failed].include?(outcome)
              return Services::EnrichmentQueue::Type::Result.new(success?: false, data: {enrichment: row}, errors: [reason.to_s])
            end

            Services::EnrichmentQueue::Type::Result.new(success?: true, data: {enrichment: row, outcome: row.outcome}, errors: [])
          end

          def ledger_outcome(outcome)
            {applied: :applied, nothing_to_apply: :nothing_to_apply, refused: :nothing_to_apply, failed: :failed}.fetch(outcome)
          end

          def apply_duplicate(request, book, other_id)
            other = ::Books::Book.find_by(id: other_id)
            if other.nil? || other.id == book.id
              return Services::EnrichmentQueue::Type::Result.new(success?: false, data: nil,
                errors: ["duplicate_of_book_id #{other_id} is not another catalogue book"])
            end

            Services::DuplicateCandidates::Flag.call(item_type: "Books::Book", ids: [book.id, other.id], source: :agent,
              evidence: {"queue_request_id" => request.id})
            row = Services::Books::Covers::Ledger.record(book: book, mode: :agent, provider: "agent", outcome: :nothing_to_apply, reason: "duplicate",
              facts: {"queue_request_id" => request.id, "duplicate_of_book_id" => other.id}, citations: request.sources.uniq)
            Services::EnrichmentQueue::Type::Result.new(success?: true, data: {enrichment: row, outcome: row.outcome}, errors: [])
          end
        end
      end
    end
  end
end
