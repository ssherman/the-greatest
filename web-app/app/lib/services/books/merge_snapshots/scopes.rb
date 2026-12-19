# frozen_string_literal: true

module Services
  module Books
    module MergeSnapshots
      # What a merge records, as data: which rows of which tables belong to the record
      # that goes away (the source) and to the record that stays (the survivor).
      #
      # Every list is ordered parents first: the record's own table, then its children,
      # then their children. Undo inserts in this order and deletes in reverse, so a
      # foreign key never points at a row that is not there yet.
      #
      # An Entry names one way a table's rows reach the record:
      #   - plain (sql nil): `t.<column> = :id`, plus `t.<type_column> = :type` for a
      #     polymorphic column;
      #   - sql: a condition on alias `t` using the binds :id and :type, for rows that
      #     reach the record through another table or through two columns.
      # A table can appear in several entries (a verification names a book twice); the
      # capture unions them by id.
      #
      # test/lib/services/books/merge_snapshots/scopes_test.rb fails when a Books::Book or
      # Books::Author association, or a foreign key to books_books or books_authors, is
      # neither listed in SOURCE nor given a reason in EXCLUDED. Add the entry, or the
      # reason, there.
      module Scopes
        Entry = Data.define(:table, :column, :type_column, :sql) do
          def initialize(table:, column: "id", type_column: nil, sql: nil)
            super
          end
        end

        def self.row(table) = Entry.new(table: table)

        def self.col(table, column, type_column = nil) = Entry.new(table: table, column: column, type_column: type_column)

        def self.cond(table, column, sql) = Entry.new(table: table, column: column, sql: sql)

        REDIRECTS_TO_OR_FROM = "t.item_type = :type AND (t.from_id = :id OR t.to_id = :id)"
        REDIRECTS_FROM = "t.item_type = :type AND t.from_id = :id"
        PAIRS_NAMING = "t.item_type = :type AND (t.item_a_id = :id OR t.item_b_id = :id)"
        BOOK_LIST_ITEMS = "SELECT li.id FROM list_items li WHERE li.listable_type = :type AND li.listable_id = :id"
        BOOK_USER_LIST_ITEMS = "SELECT uli.id FROM user_list_items uli WHERE uli.listable_type = :type AND uli.listable_id = :id"

        # Source of a book merge: what the source's destroy! deletes or nulls (its
        # dependent: associations, the cascades under them, the foreign keys with no
        # association) plus the rows the merger moves or rewrites on its way out.
        BOOK_SOURCE = [
          row("books_books"),
          col("ai_chats", "parent_id", "parent_type"),
          col("enrichments", "enrichable_id", "enrichable_type"),
          col("enrichment_requests", "enrichable_id", "enrichable_type"),
          col("descriptions", "describable_id", "describable_type"),
          col("reviews", "reviewable_id", "reviewable_type"),
          col("review_summaries", "reviewable_id", "reviewable_type"),
          col("corrections", "correctable_id", "correctable_type"),
          cond("correction_fields", "correction_id",
            "t.correction_id IN (SELECT c.id FROM corrections c WHERE c.correctable_type = :type AND c.correctable_id = :id)"),
          col("books_editions", "book_id"),
          col("books_book_authors", "book_id"),
          col("books_credits", "creditable_id", "creditable_type"),
          col("books_verifications", "book_id"),
          col("books_verifications", "pair_book_id"),
          col("books_verification_findings", "book_id"),
          col("books_verification_findings", "other_book_id"),
          col("books_rebuild_book_surveys", "book_id"),
          col("books_edition_candidates", "book_id"),
          col("books_goodreads_editions", "book_id"),
          col("alternate_titles", "titleable_id", "titleable_type"),
          col("identifiers", "identifiable_id", "identifiable_type"),
          col("books_identifier_rejections", "book_id"),
          col("cleared_fields", "clearable_id", "clearable_type"),
          col("human_set_fields", "settable_id", "settable_type"),
          col("images", "parent_id", "parent_type"),
          col("external_links", "parent_id", "parent_type"),
          col("buy_links", "purchasable_id", "purchasable_type"),
          col("category_items", "item_id", "item_type"),
          col("books_book_countries", "book_id"),
          col("list_items", "listable_id", "listable_type"),
          col("user_list_items", "listable_id", "listable_type"),
          col("ranked_items", "item_id", "item_type"),
          col("books_series_books", "book_id"),
          col("books_book_relationships", "book_id"),
          col("books_book_relationships", "related_book_id"),
          col("books_series", "representative_book_id"),
          col("match_decisions", "record_id", "record_type"),
          col("match_decisions", "subject_id", "subject_type"),
          cond("match_decisions", "subject_id", "t.subject_type = 'ListItem' AND t.subject_id IN (#{BOOK_LIST_ITEMS})"),
          col("books_book_submissions", "book_id"),
          cond("books_book_submissions", "list_item_id", "t.list_item_id IN (#{BOOK_LIST_ITEMS})"),
          cond("books_book_submissions", "user_list_item_id", "t.user_list_item_id IN (#{BOOK_USER_LIST_ITEMS})"),
          cond("record_redirects", "to_id", REDIRECTS_TO_OR_FROM),
          cond("duplicate_candidates", "item_a_id", PAIRS_NAMING)
        ].freeze

        # Survivor of a book merge: its own row and the tables the merger writes on its
        # side. Its other rows (readers' shelves, reviews, ...) are never touched.
        BOOK_SURVIVOR = [
          row("books_books"),
          col("identifiers", "identifiable_id", "identifiable_type"),
          col("books_identifier_rejections", "book_id"),
          col("list_items", "listable_id", "listable_type"),
          col("category_items", "item_id", "item_type"),
          col("books_book_countries", "book_id"),
          col("books_book_submissions", "book_id"),
          col("alternate_titles", "titleable_id", "titleable_type"),
          col("cleared_fields", "clearable_id", "clearable_type"),
          col("human_set_fields", "settable_id", "settable_type"),
          col("buy_links", "purchasable_id", "purchasable_type"),
          col("descriptions", "describable_id", "describable_type"),
          col("review_summaries", "reviewable_id", "reviewable_type"),
          col("books_series", "representative_book_id"),
          cond("record_redirects", "from_id", REDIRECTS_FROM)
        ].freeze

        AUTHOR_SOURCE = [
          row("books_authors"),
          col("ai_chats", "parent_id", "parent_type"),
          col("enrichments", "enrichable_id", "enrichable_type"),
          col("enrichment_requests", "enrichable_id", "enrichable_type"),
          col("descriptions", "describable_id", "describable_type"),
          col("books_author_relationships", "from_author_id"),
          col("books_author_relationships", "to_author_id"),
          col("books_credits", "author_id"),
          col("books_book_authors", "author_id"),
          col("books_author_countries", "author_id"),
          col("books_author_duplicate_checks", "author_id"),
          col("identifiers", "identifiable_id", "identifiable_type"),
          col("cleared_fields", "clearable_id", "clearable_type"),
          col("images", "parent_id", "parent_type"),
          col("external_links", "parent_id", "parent_type"),
          col("category_items", "item_id", "item_type"),
          col("ranked_items", "item_id", "item_type"),
          col("match_decisions", "record_id", "record_type"),
          col("match_decisions", "subject_id", "subject_type"),
          cond("record_redirects", "to_id", REDIRECTS_TO_OR_FROM),
          cond("duplicate_candidates", "item_a_id", PAIRS_NAMING)
        ].freeze

        AUTHOR_SURVIVOR = [
          row("books_authors"),
          col("identifiers", "identifiable_id", "identifiable_type"),
          col("descriptions", "describable_id", "describable_type"),
          col("category_items", "item_id", "item_type"),
          col("books_author_countries", "author_id"),
          col("cleared_fields", "clearable_id", "clearable_type"),
          cond("record_redirects", "from_id", REDIRECTS_FROM)
        ].freeze

        SOURCE = {"Books::Book" => BOOK_SOURCE, "Books::Author" => AUTHOR_SOURCE}.freeze
        SURVIVOR = {"Books::Book" => BOOK_SURVIVOR, "Books::Author" => AUTHOR_SURVIVOR}.freeze

        # [table, column] pairs the coverage test would otherwise demand in SOURCE, each
        # with the reason it is not captured. Nothing is excluded today: derived rows
        # (ranked_items, review_summaries, verification) are captured like the rest, so
        # undo has one rule for every table. The scoped has_one duplicates
        # (primary_image, primary_ranked_item) are skipped by the test by name, since they
        # read rows another association already captures.
        EXCLUDED = {"Books::Book" => {}, "Books::Author" => {}}.freeze

        def self.source(item_type) = SOURCE.fetch(item_type)

        def self.survivor(item_type) = SURVIVOR.fetch(item_type)
      end
    end
  end
end
