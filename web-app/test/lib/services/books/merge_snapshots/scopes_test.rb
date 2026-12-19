require "test_helper"

module Services
  module Books
    module MergeSnapshots
      class ScopesTest < ActiveSupport::TestCase
        # Scoped has_one duplicates of an association that is captured itself.
        SCOPED_DUPLICATES = %i[primary_image primary_ranked_item].freeze

        test "every association of Books::Book is captured or excluded with a reason" do
          assert_associations_covered ::Books::Book, "Books::Book"
        end

        test "every association of Books::Author is captured or excluded with a reason" do
          assert_associations_covered ::Books::Author, "Books::Author"
        end

        test "every foreign key to books_books is captured or excluded" do
          assert_foreign_keys_covered "books_books", "Books::Book"
        end

        test "every foreign key to books_authors is captured or excluded" do
          assert_foreign_keys_covered "books_authors", "Books::Author"
        end

        test "every list starts with the record's own table" do
          assert_equal "books_books", Scopes.source("Books::Book").first.table
          assert_equal "books_books", Scopes.survivor("Books::Book").first.table
          assert_equal "books_authors", Scopes.source("Books::Author").first.table
          assert_equal "books_authors", Scopes.survivor("Books::Author").first.table
        end

        test "a table's parents come before the tables that point at it" do
          tables = Scopes.source("Books::Book").map(&:table)
          assert_operator tables.index("corrections"), :<, tables.index("correction_fields")
          assert_operator tables.index("list_items"), :<, tables.index("books_book_submissions")
          assert_operator tables.index("match_decisions"), :<, tables.index("books_book_submissions")
          assert_operator tables.index("match_decisions"), :<, tables.index("enrichments")
          assert_operator tables.index("match_decisions"), :<, tables.index("books_goodreads_editions")
          assert_operator tables.index("ai_chats"), :<, tables.index("enrichments")
          assert_operator tables.index("enrichments"), :<, tables.index("enrichment_requests")
        end

        private

        def captured(item_type)
          Scopes.source(item_type).map { |entry| [entry.table, entry.column] }
        end

        def assert_associations_covered(model, item_type)
          covered = captured(item_type)
          excluded = Scopes::EXCLUDED.fetch(item_type).keys

          model.reflect_on_all_associations.each do |reflection|
            next if reflection.belongs_to? || reflection.options[:through] || SCOPED_DUPLICATES.include?(reflection.name)

            key = [reflection.klass.table_name, reflection.foreign_key.to_s]
            assert covered.include?(key) || excluded.include?(key),
              "#{item_type}##{reflection.name} (#{key.inspect}) is neither captured by Scopes nor listed in Scopes::EXCLUDED"
          end
        end

        def assert_foreign_keys_covered(to_table, item_type)
          connection = ActiveRecord::Base.connection
          covered = captured(item_type)
          excluded = Scopes::EXCLUDED.fetch(item_type).keys

          keys = connection.tables.flat_map { |table| connection.foreign_keys(table) }
            .select { |foreign_key| foreign_key.to_table == to_table && foreign_key.from_table != to_table }
            .map { |foreign_key| [foreign_key.from_table, foreign_key.column.to_s] }

          assert keys.any?, "expected foreign keys to #{to_table}"
          keys.each do |key|
            assert covered.include?(key) || excluded.include?(key),
              "foreign key #{key.inspect} to #{to_table} is neither captured by Scopes nor listed in Scopes::EXCLUDED"
          end
        end
      end
    end
  end
end
