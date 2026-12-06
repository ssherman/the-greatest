# frozen_string_literal: true

module Services
  module Books
    module Covers
      module Sweep
        # The books the sweep may try, in the order it tries them: titled,
        # reviewed books with no usable cover that Amazon has already been asked
        # about, ranked first (by rank), then unranked ones in order of how many
        # readers list them. A book the sweep already tried (a provider "sweep"
        # books.cover row) is left alone until something it could use is newer
        # than that row: an edition image, its Goodreads page, or its Goodreads
        # id identifier. A row that ended on a failed download is retried after a week.
        class Candidates
          extend QueueTypes::BookScope

          GOODREADS_ID = "books_work_goodreads_id"
          # Digits only, and short enough for bigint: production holds ids that
          # are slugs or junk, and a blind cast failed there.
          # A book whose last sweep ended on a failed download is tried again
          # after this long.
          RETRY_DOWNLOAD_AFTER = 7.days
          ID_PATTERN = "^[0-9]{1,15}$"

          class << self
            def ids(limit:, exclude: [])
              relation = relation_for
              relation = relation.where.not(id: exclude) if exclude.any?
              relation.order(Arel.sql("#{priority_sql}, books_books.user_list_users_count DESC, books_books.id")).limit(limit).pluck(:id)
            end

            def eligible?(book)
              relation_for.where(id: book.id).exists?
            end

            private

            def relation_for
              ::Books::Book
                .where(provisional: false)
                .where("books_books.title IS NOT NULL AND btrim(books_books.title) <> ''")
                .where.not(amazon_enriched_at: nil)
                .where(Rules.needs_cover_sql)
                .joins(ranked_join_sql)
                .where("ranked_items.rank IS NOT NULL OR books_books.user_list_users_count >= ?", min_users)
                .joins(sweep_join_sql)
                .where("sweep.at IS NULL OR sweep.at < GREATEST(#{newest_edition_image_sql}, #{newest_page_sql}, #{newest_identifier_sql}) " \
                  "OR (sweep.reason = 'download_failed' AND sweep.at < ?)", RETRY_DOWNLOAD_AFTER.ago)
            end

            def min_users = Rails.application.config.x.book_covers.sweep_min_user_list_users

            def sweep_join_sql
              "LEFT JOIN LATERAL (SELECT e.created_at AS at, e.reason FROM enrichments e " \
                "WHERE e.enrichable_type = 'Books::Book' AND e.enrichable_id = books_books.id " \
                "AND e.kind = '#{Ledger::KIND}' AND e.provider = 'sweep' ORDER BY e.created_at DESC, e.id DESC LIMIT 1) sweep ON TRUE"
            end

            def newest_edition_image_sql
              "(SELECT max(i.created_at) FROM images i INNER JOIN books_editions be ON be.id = i.parent_id " \
                "WHERE i.parent_type = 'Books::Edition' AND be.book_id = books_books.id)"
            end

            def newest_page_sql
              "(SELECT max(p.updated_at) FROM identifiers gi INNER JOIN books_goodreads_pages p " \
                "ON p.goodreads_book_id = CASE WHEN gi.value ~ '#{ID_PATTERN}' THEN gi.value::bigint END " \
                "WHERE #{goodreads_identifier_sql})"
            end

            def newest_identifier_sql
              "(SELECT max(gi.created_at) FROM identifiers gi WHERE #{goodreads_identifier_sql})"
            end

            def goodreads_identifier_sql
              "gi.identifiable_type = 'Books::Book' AND gi.identifiable_id = books_books.id " \
                "AND gi.identifier_type = #{::Identifier.identifier_types.fetch(GOODREADS_ID)}"
            end
          end
        end
      end
    end
  end
end
