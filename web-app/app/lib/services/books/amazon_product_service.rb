# frozen_string_literal: true

module Services
  module Books
    # Amazon enrichment for books.
    #
    # Unlike music and games, where a validated match is just an ExternalLink, a
    # books match is a Books::Edition: an Amazon book product IS a specific
    # printing, with its own ISBN, binding, publisher and page count. The buy
    # link and the cover hang off that edition.
    class AmazonProductService < ::Services::Amazon::BaseProductService
      # Audible. The plain Books search never surfaces audiobooks, so legacy ran
      # a second pass against this node and so do we.
      AUDIBLE_BROWSE_NODE = "18145289011"

      AMAZON_RESOURCES = (
        ::Services::Amazon::BaseProductService::AMAZON_RESOURCES + ["itemInfo.externalIds"]
      ).freeze

      # The bindings a "buy the book" link should point at. Legacy's
      # set_primary_amazon_url used exactly this list, deliberately excluding
      # ebook and audiobook.
      PHYSICAL_BINDINGS = %w[hardcover paperback mass_market].freeze

      TRUSTED_ISBN_SOURCES = %w[open_library worldcat goodreads].freeze

      # The only failures that will repeat on every run for this book: it cannot
      # be searched at all until someone edits it. Every other failure (Amazon,
      # the AI call, the buy-link sync, an unexpected error) may clear on retry.
      TITLE_REQUIRED = "Book title required"
      AUTHORS_REQUIRED = "Book must have at least one author"
      PERMANENT_ERRORS = [TITLE_REQUIRED, AUTHORS_REQUIRED].freeze

      # First key of the two-key Postgres advisory lock that serialises
      # enrichment of one book, keyed (LOCK_NAMESPACE, book id). A literal
      # integer, not a hash, so it cannot collide with the app's other locks:
      # EnrichmentQueue::Apply uses hashtext(...) as its first key, and every
      # other advisory lock in the app uses the one-key form.
      LOCK_NAMESPACE = 1_866_190_341

      def self.call(book:)
        new(book).call
      end

      def initialize(book)
        super
        @persisted = []
      end

      # One enrichment per book at a time. Two runs would each pick a buy
      # edition from a half-written set and the slower writer would win. The
      # lock is session-level (the run makes HTTP calls and must not sit in one
      # transaction) and Postgres frees it if the worker dies. A run that finds
      # the book locked does nothing and says so; its caller retries later.
      #
      # Every successful run, including the early "No products found" and "No
      # matching products found" returns, then syncs the book's buy links with
      # the editions this run refreshed. A failed run does not.
      def call
        ::Books::Book.with_connection do |connection|
          # Set before the acquire: if that raises after the server granted the
          # lock, the ensure must still release it. Only a plain false skips it.
          release = true
          begin
            return locked_result unless (release = acquire_lock(connection))

            result = super
            result[:success] ? sync_buy_links(result) : result
          ensure
            release_lock(connection) if release
          end
        end
      end

      private

      alias_method :book, :record

      def locked_result
        {success: false, locked: true, error: "Book #{book.id} is already being enriched"}
      end

      def sync_buy_links(result)
        sync = ::Services::Books::BuyLinks::Sync.call(
          book: book, fresh_edition_ids: @persisted.map { |entry| entry[:edition].id }
        )
        return result if sync.success?

        failure("Buy link sync failed: #{Array(sync.errors).join(", ")}")
      end

      # The only place that takes the lock (tests stub it). Uncached: inside the
      # Rails executor select_value is answered from the query cache, so a
      # repeated lock or unlock would never reach the server.
      def acquire_lock(connection) = lock_query(connection, "pg_try_advisory_lock")

      # Never raises: it runs in an ensure and must not mask the run's own error.
      def release_lock(connection)
        return if lock_query(connection, "pg_advisory_unlock")

        Rails.logger.warn "Books::AmazonProductService #{book.id}: advisory lock was already lost"
      rescue => e
        Rails.logger.warn "Books::AmazonProductService #{book.id}: releasing the advisory lock failed: #{e.class}: #{e.message}"
        # The lock may still sit on this pooled session, where it would lock the
        # book out of every later run. Dropping the session makes Postgres free it.
        begin
          connection.disconnect!
        rescue
          nil
        end
      end

      def lock_query(connection, function)
        connection.uncached do
          connection.select_value("SELECT #{function}($1::integer, $2::integer)", "Books::AmazonProductService lock", [LOCK_NAMESPACE, book.id])
        end
      end

      def validation_errors
        return [TITLE_REQUIRED] if book.title.blank?
        return [AUTHORS_REQUIRED] if book.authors.empty?
        []
      end

      def search_param_sets
        keywords = [book.title, book.authors.map(&:name).join(" ")].join(" ").squeeze(" ").strip

        sets = [
          {keywords: keywords, search_index: "Books"},
          {keywords: keywords, search_index: "Books", browse_node_id: AUDIBLE_BROWSE_NODE}
        ]
        isbn = trusted_isbn13
        sets.unshift({keywords: isbn, search_index: "Books"}) if isbn
        sets
      end

      # An ISBN from an independent catalogue finds the exact work faster than a
      # title search does. Legacy ISBNs are unverified and never count. One ISBN
      # only: the best by trust rank (Open Library/WorldCat over Goodreads).
      def trusted_isbn13
        book.identifiers
          .where(identifier_type: :books_work_isbn13, source: TRUSTED_ISBN_SOURCES)
          .max_by { |identifier| [Identifier.trust_rank(identifier.source), -identifier.id] }
          &.value
      end

      def match_task_class
        ::Services::Ai::Tasks::Books::AmazonBookMatchTask
      end

      def persist_match(match, product)
        # An edition must be exactly this book. The AI's yes is not enough to
        # let a box set or omnibus become one.
        if ::Services::Books::AmazonBookCheck.set?(book, product)
          Rails.logger.info "Skipping set product #{product["asin"]} for book #{book.id}"
          return
        end

        if ::Services::Books::IdentifierRejections::Check.new(book).rejected?("books_edition_asin", product["asin"])
          Rails.logger.info "event=identifier_rejected_skip book_id=#{book.id} identifier_type=books_edition_asin value=#{product["asin"]}"
          return
        end

        edition = ::Services::Books::AmazonEditionUpserter.call(book: book, product: product).edition
        @persisted << {edition: edition, product: product}
        write_book_identifiers(product)

        link = upsert_external_link(parent: edition, product: product)
        attach_cover(target: edition, source: "amazon_edition", url: product.dig("images", "primary", "large", "url"))
        link
      end

      # Only an exact match may put identifiers on the book itself. A failure
      # here must not fail the run: the edition is already persisted.
      def write_book_identifiers(product)
        return unless ::Services::Books::AmazonBookCheck.same_book?(book, product)

        ::Services::Books::AmazonBookIdentifiers.call(book: book, product: product)
      rescue => e
        @errors << "Failed to write book identifiers for ASIN #{product["asin"]}: #{e.message}"
        Rails.logger.error "Book identifier error for book #{book.id}, ASIN #{product["asin"]}: #{e.message}"
        nil
      end

      def after_persist(_validated_results, _search_results)
        attach_book_cover
      end

      # The cover comes from the best-selling physical edition THAT HAS ONE.
      # Ranking without that filter would let a coverless rank-winner leave the
      # book with no cover at all, when a lower-ranked physical edition has one.
      # When no physical edition has a cover, the first edition with one in
      # binding order (ebook, then audiobook...) is better than no cover.
      def attach_book_cover
        entry = best_physical { |candidate| image_url_for(candidate[:product]).present? } || fallback_cover_entry
        return if entry.nil?

        attach_cover(target: book, source: "amazon", url: image_url_for(entry[:product]))
      end

      def fallback_cover_entry
        @persisted
          .select { |entry| image_url_for(entry[:product]).present? }
          .min_by do |entry|
            [
              ::Services::Books::Covers::Rules::BINDING_ORDER.index(entry[:edition].book_binding.to_s) || ::Services::Books::Covers::Rules::BINDING_ORDER.size,
              entry[:edition].popularity || Float::INFINITY
            ]
          end
      end

      # Every cover goes through the shared rules: a size floor, and a small
      # cover is upgraded by a bigger one. A refused or kept cover is not an error.
      def attach_cover(target:, source:, url:)
        return if url.blank?

        result = ::Services::Books::Covers::Attach.call(target: target, source: source, url: url)
        @errors << "Image download failed: #{result.data[:reason]}" unless result.success?
      end

      def best_physical
        candidates = @persisted.select { |entry| PHYSICAL_BINDINGS.include?(entry[:edition].book_binding) }
        candidates = candidates.select { |entry| yield(entry) } if block_given?
        candidates.min_by { |entry| entry[:edition].popularity || Float::INFINITY }
      end
    end
  end
end
