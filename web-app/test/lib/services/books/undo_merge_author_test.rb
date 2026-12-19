require "test_helper"

module Services
  module Books
    class UndoMergeAuthorTest < ActiveSupport::TestCase
      TYPE = "Books::Author"

      setup do
        @source = books_authors(:bachman)
        @target = books_authors(:king)
        ::Services::RankingConfigurations::RequestRefresh.stubs(:call)
        ::Services::RankingConfigurations::RequestRefresh.stubs(:call_for_ids)
      end

      test "round trip restores both authors" do
        build_rows_in_every_table
        before_dump = dump([@source.id, @target.id])

        merge!(@source, @target)
        result = undo!

        assert result.success?, result.errors.inspect
        assert_equal [], result.data[:report]["held_back"]
        assert_same_rows before_dump, dump([@source.id, @target.id])
      end

      test "chained author merges keep the later merge's alternate names" do
        later = ::Books::Author.create!(name: "John Swithen")
        merge!(@source, @target)
        merge!(later, @target)

        result = undo!

        assert result.success?, result.errors.inspect
        names = @target.reload.alternate_names
        assert_includes names, "John Swithen"
        assert_not_includes names, "Richard Bachman"
        assert_equal ::Services::Text::PersonNameKey.all([@target.name, *names]), @target.name_keys
        assert_empty ::Services::Text::PersonNameKey.all(["Richard Bachman"]) & @target.name_keys
        assert_not result.data[:report]["held_back"].any? { |entry| entry["column"] == "name_keys" }
        assert_equal ::Services::Text::PersonNameKey.all([@source.reload.name, *@source.alternate_names]), @source.name_keys
      end

      test "undo reindexes the books whose authorship moved back" do
        moved = [books_books(:of_mice_and_men), books_books(:crime_and_punishment)]
        moved.each_with_index { |book, i| ::Books::BookAuthor.create!(book: book, author: @source, position: i + 5) }
        merge!(@source, @target)
        SearchIndexRequest.delete_all

        undo!

        moved.each do |book|
          assert SearchIndexRequest.exists?(parent_type: "Books::Book", parent_id: book.id, action: "index_item"), "no index request for #{book.id}"
        end
        [@source.id, @target.id].each do |id|
          assert SearchIndexRequest.exists?(parent_type: TYPE, parent_id: id, action: "index_item")
        end
      end

      test "follow-ups do not reindex a book the source was never credited on" do
        own = books_books(:of_mice_and_men)
        merge!(@source, @target)
        snapshot = ::Books::MergeSnapshot.live.sole
        # A survivor-only credit in the snapshot, as a snapshot of a placeholder survivor
        # with a long bibliography would hold.
        snapshot.after["books_book_authors"] = Array(snapshot.after["books_book_authors"]) +
          [{"id" => 0, "book_id" => own.id, "author_id" => @target.id}]
        SearchIndexRequest.delete_all

        UndoMerge::FollowUps.call(snapshot: snapshot)

        assert_not SearchIndexRequest.exists?(parent_type: "Books::Book", parent_id: own.id)
      end

      test "follow-ups refresh the rankings the merge touched and recount categories" do
        config = ranking_configurations(:books_authors_global)
        RankedItem.create!(item: @source, ranking_configuration: config, rank: 5)
        category = ::Books::Category.create!(name: "Horror authors", category_type: :genre)
        CategoryItem.create!(category: category, item: @source)
        merge!(@source, @target)
        ::Services::RankingConfigurations::RequestRefresh.expects(:call_for_ids).with([config.id], delay: 5.minutes)

        undo!

        assert_equal CategoryItem.where(category: category).count, category.reload.item_count
      end

      private

      def merge!(source, target)
        result = ::Books::Author::Merger.call(source: source, target: target)
        assert result.success?, result.errors.inspect
        result
      end

      def undo!(note: "undo")
        UndoMerge.call(item_type: TYPE, source_id: @source.id, note: note)
      end

      def pair = [@source.id, @target.id].minmax

      def assert_same_rows(expected, actual)
        differences = (expected.keys | actual.keys).sort.each_with_object([]) do |table, found|
          was = expected.fetch(table, []).index_by { |row| row["id"] }
          now = actual.fetch(table, []).index_by { |row| row["id"] }
          (was.keys | now.keys).each do |id|
            next if was[id] == now[id]

            found << "#{table} #{id}: #{row_difference(was[id], now[id])}"
          end
        end
        assert_empty differences, differences.join("\n")
      end

      def row_difference(was, now)
        return "missing" unless now
        return "extra #{now.inspect}" unless was

        (was.keys | now.keys).reject { |column| was[column] == now[column] }
          .map { |column| "#{column} #{was[column].inspect} -> #{now[column].inspect}" }.join(", ")
      end

      def dump(ids)
        tables = Hash.new { |hash, key| hash[key] = [] }
        ids.each do |id|
          [MergeSnapshots::Scopes.source(TYPE), MergeSnapshots::Scopes.survivor(TYPE)].each do |entries|
            MergeSnapshots::Capture.rows(entries, id: id, type: TYPE).each { |table, rows| tables[table].concat(rows) }
          end
        end
        tables.transform_values do |rows|
          rows.uniq { |row| row["id"] }.sort_by { |row| row["id"] }.map { |row| row.except("updated_at") }
            .reject { |row| row["item_a_id"] == pair.first && row["item_b_id"] == pair.last }
        end.reject { |_table, rows| rows.empty? }
      end

      def build_rows_in_every_table
        shared = books_books(:got)
        own = books_books(:crime_and_punishment)
        ::Books::BookAuthor.create!(book: shared, author: @source, position: 7)
        ::Books::BookAuthor.create!(book: own, author: @source, position: 9)

        ::Books::Credit.create!(author: @source, creditable: own, role: :translator)
        ::Books::Credit.create!(author: @source, creditable: shared, role: :editor)
        ::Books::Credit.create!(author: @target, creditable: shared, role: :editor)

        Identifier.create!(identifiable: @source, identifier_type: :books_author_viaf, value: "11111", source: :worldcat)
        Identifier.create!(identifiable: @source, identifier_type: :books_author_isni, value: "0000000012345678", source: :open_library)
        Identifier.create!(identifiable: @target, identifier_type: :books_author_isni, value: "0000000012345678", source: :legacy)

        ::Books::AuthorRelationship.create!(from_author: @source, to_author: books_authors(:tolstoy), relation_type: :pseudonym_of)
        ::Books::AuthorRelationship.create!(from_author: books_authors(:garnett), to_author: @source, relation_type: :member_of)

        ::Books::AuthorCountry.create!(author: @source, country: books_countries(:japanese))
        ::Books::AuthorCountry.create!(author: @source, country: books_countries(:unknown))
        ::Books::AuthorCountry.create!(author: @target, country: books_countries(:unknown))

        @source.update!(alternate_names: ["R. Bachman"], birth_year: 1947, gender: :male)

        Description.create!(describable: @source, kind: :blurb, locale: "en", source: :manual, content: "Moved.", rank: :preferred)
        Description.create!(describable: @target, kind: :blurb, locale: "en", source: :ai_generated, content: "Target's.", rank: :preferred)

        category = ::Books::Category.create!(name: "Horror authors", category_type: :genre)
        CategoryItem.create!(category: category, item: @source)

        RankedItem.create!(item: @source, ranking_configuration: ranking_configurations(:books_authors_global), rank: 5)

        DuplicateCandidate.create!(item_type: TYPE, item_a_id: [books_authors(:garnett).id, @source.id].min,
          item_b_id: [books_authors(:garnett).id, @source.id].max, source: :agent)
        RecordRedirect.create!(item_type: TYPE, from_id: books_authors(:excluded_placeholder).id, to_id: @source.id)
      end
    end
  end
end
