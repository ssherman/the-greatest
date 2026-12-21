require "test_helper"

module Services
  module Books
    module MergeSnapshots
      class FromBackupTest < ActiveSupport::TestCase
        TYPE = "Books::Book"

        setup do
          @source = books_books(:crime_and_punishment)
          @target = books_books(:war_and_peace)
          @merged_at = Time.current.change(usec: 0) - 1.hour
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          GenerateUserFavoritesListsJob.stubs(:perform_async)
          ::Services::RankingConfigurations::RequestRefresh.stubs(:call)
          ::Services::RankingConfigurations::RequestRefresh.stubs(:call_for_ids)
          ::Services::Books::BuyLinks::Sync.stubs(:call).returns(stub(success?: true))
        end

        test "a snapshot built from a backup undoes a pre-snapshot merge" do
          edition = ::Books::Edition.create!(book: @source, title: "Pevear translation")
          list_items = [
            ListItem.create!(list: lists(:basic_list), listable: @source, position: 3),
            ListItem.create!(list: lists(:another_list), listable: @source, position: 2)
          ]
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)
          later = travel_to(@merged_at + 10.minutes) do
            Identifier.create!(identifiable: @target, identifier_type: :books_work_oclc_id, value: "777")
          end

          result = load_snapshot!(backup)
          undone = UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "pre-snapshot merge")

          assert undone.success?, undone.errors.inspect
          assert ::Books::Book.exists?(@source.id)
          assert_equal @source.id, edition.reload.book_id
          assert_equal [@source.id, @source.id], list_items.map { |item| item.reload.listable_id }
          assert_not_includes @target.reload.alternate_titles, "Crime and Punishment"
          assert_includes @target.alternate_titles, "Voyna i mir"
          assert_equal @target.id, later.reload.identifiable_id
          assert result.success?
        end

        test "source rows: before is the backup, after holds only the rows that still exist with their reference moved" do
          edition = ::Books::Edition.create!(book: @source, title: "Pevear translation")
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)
          data = from_backup(backup).data

          assert_equal backup["source"]["books_books"], data[:before]["books_books"].select { |row| row["id"] == @source.id }
          assert_not data[:after].fetch("books_books", []).any? { |row| row["id"] == @source.id }

          before_edition = row(data[:before], "books_editions", edition.id)
          after_edition = row(data[:after], "books_editions", edition.id)
          assert_equal @source.id, before_edition["book_id"]
          assert_equal before_edition.merge("book_id" => @target.id), after_edition
        end

        test "a source row whose reference the merge nulled takes the null in after" do
          series = ::Books::Series.create!(title: "Dostoevsky shelf", representative_book: @source)
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)
          series.update_columns(representative_book_id: nil)
          data = from_backup(backup).data

          assert_equal @source.id, row(data[:before], "books_series", series.id)["representative_book_id"]
          assert_nil row(data[:after], "books_series", series.id)["representative_book_id"]
        end

        test "survivor row: only the columns the merge fills, and only where they changed" do
          @source.update!(word_count: 211_000, first_published_year: 1866)
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)
          data = from_backup(backup).data

          before = row(data[:before], "books_books", @target.id)
          after = row(data[:after], "books_books", @target.id)
          # book_length is derived from word_count on save, so the source carries one too and the merge fills it.
          assert_equal ["id", "word_count", "book_length", "first_published_year", "alternate_titles"].sort, before.keys.sort
          assert_equal after.keys.sort, before.keys.sort
          assert_equal [nil, 211_000], [before["word_count"], after["word_count"]]
          assert_equal [1869, 1866], [before["first_published_year"], after["first_published_year"]]
          assert_equal @target.reload.alternate_titles, after["alternate_titles"]
          assert_equal @target.alternate_titles - ["Crime and Punishment"], before["alternate_titles"]
        end

        test "an alternate title the survivor already had in the backup is not taken off" do
          @source.update_columns(alternate_titles: ["Voyna i mir", "Prestupleniye"])
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)
          before = row(from_backup(backup).data[:before], "books_books", @target.id)

          assert_includes before["alternate_titles"], "Voyna i mir"
          assert_not_includes before["alternate_titles"], "Prestupleniye"
          assert_not_includes before["alternate_titles"], "Crime and Punishment"
        end

        test "survivor-side rows created in the window are added; rows created outside it are not" do
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)
          inside = travel_to(@merged_at + 90.seconds) { make_identifier(@target, "inside") }
          outside = travel_to(@merged_at + 3.minutes) { make_identifier(@target, "outside") }
          data = from_backup(backup).data

          assert_includes data[:added].fetch("identifiers"), inside.id
          assert_not_includes data[:added].fetch("identifiers"), outside.id
          assert_equal inside.id, row(data[:after], "identifiers", inside.id)["id"]
          assert_nil row(data[:after], "identifiers", outside.id)
          assert_nil row(data[:before], "identifiers", inside.id)
          merged_title = AlternateTitle.find_by!(titleable: @target, title: "Crime and Punishment")
          assert_includes data[:added].fetch("alternate_titles"), merged_title.id
        end

        test "survivor-side backup rows updated in the window go in whole; rows untouched since are left out" do
          touched = ListItem.create!(list: lists(:basic_list), listable: @target, position: 1)
          untouched = ListItem.create!(list: lists(:another_list), listable: @target, position: 4)
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)
          travel_to(@merged_at + 30.seconds) { touched.update!(position: 9) }
          travel_to(@merged_at + 10.minutes) { untouched.update!(position: 5) }
          data = from_backup(backup).data

          backup_row = backup["survivor"]["list_items"].find { |item| item["id"] == touched.id }
          assert_equal backup_row, row(data[:before], "list_items", touched.id)
          assert_equal 9, row(data[:after], "list_items", touched.id)["position"]
          assert_nil row(data[:before], "list_items", untouched.id)
          assert_nil row(data[:after], "list_items", untouched.id)
        end

        test "affected ranking configurations come from the source's backup rows and the survivor's rows now" do
          config = ranking_configurations(:books_global)
          RankedItem.create!(ranking_configuration: config, item: @source, rank: 1, score: 1)
          backup = backup_of(TYPE, @source.id, @target.id)

          merge_without_snapshot!(@source, @target)

          assert_includes from_backup(backup).data[:affected_ranking_configuration_ids], config.id
        end

        test "fails when the backup has no row for the source" do
          backup = backup_of(TYPE, @source.id, @target.id)
          backup["source"].delete("books_books")

          result = from_backup(backup)

          assert_not result.success?
          assert_match(/#{@source.id}/, result.errors.join)
        end

        test "fails when the survivor no longer exists" do
          backup = backup_of(TYPE, @source.id, @target.id)

          result = FromBackup.call(backup: backup, item_type: TYPE, source_id: @source.id, target_id: 0, merged_at: @merged_at)

          assert_not result.success?
        end

        test "capture leaves out tables and columns the database does not have" do
          entries = Scopes.source(TYPE) + [
            Scopes.row("no_such_table"),
            Scopes.col("books_editions", "no_such_column")
          ]
          Scopes.stubs(:source).with(TYPE).returns(entries)
          ::Books::Edition.create!(book: @source, title: "Pevear translation")

          captured = FromBackup.capture(item_type: TYPE, source_id: @source.id, target_id: @target.id)

          assert captured["source"]["books_editions"].any?
          assert_not captured["source"].key?("no_such_table")
          assert_equal ["no_such_table id", "books_editions no_such_column"], FromBackup.unavailable_entries(TYPE).map { |entry| "#{entry.table} #{entry.column}" }
        end

        test "an author snapshot from a backup undoes the merge" do
          source = books_authors(:bachman)
          target = books_authors(:king)
          source.update!(death_year: 2030, alternate_names: ["Dick Bachman"])
          credit = ::Books::BookAuthor.create!(book: books_books(:of_mice_and_men), author: source, position: 5)
          backup = backup_of("Books::Author", source.id, target.id)

          travel_to(@merged_at) do
            merged = ::Books::Author::Merger.call(source: source, target: target)
            assert merged.success?, merged.errors.inspect
          end
          ::Books::MergeSnapshot.where(item_type: "Books::Author", source_id: source.id).delete_all

          data = FromBackup.call(backup: backup, item_type: "Books::Author", source_id: source.id,
            target_id: target.id, merged_at: @merged_at).data
          ::Books::MergeSnapshot.create!(item_type: "Books::Author", source_id: source.id, target_id: target.id,
            merged_via: :api, **data.slice(:before, :after, :added))
          undone = UndoMerge.call(item_type: "Books::Author", source_id: source.id, note: "pre-snapshot merge")

          assert undone.success?, undone.errors.inspect
          assert_equal source.id, credit.reload.author_id
          target.reload
          assert_nil target.death_year
          assert_not_includes target.alternate_names, "Richard Bachman"
          assert_not_includes target.alternate_names, "Dick Bachman"
        end

        private

        # The capture as it comes back from the JSON file the rake task writes.
        def backup_of(type, source_id, target_id)
          JSON.parse(JSON.generate(FromBackup.capture(item_type: type, source_id: source_id, target_id: target_id)))
        end

        # A merge made before snapshots existed: the merger writes one, so drop it.
        def merge_without_snapshot!(source, target)
          travel_to(@merged_at) do
            merged = ::Books::Book::Merger.call(source: source, target: target)
            assert merged.success?, merged.errors.inspect
          end
          ::Books::MergeSnapshot.where(item_type: TYPE, source_id: source.id).delete_all
        end

        def from_backup(backup)
          FromBackup.call(backup: backup, item_type: TYPE, source_id: @source.id, target_id: @target.id, merged_at: @merged_at)
        end

        def load_snapshot!(backup)
          result = from_backup(backup)
          assert result.success?, result.errors.inspect
          ::Books::MergeSnapshot.create!(item_type: TYPE, source_id: @source.id, target_id: @target.id,
            merged_via: :api, **result.data.slice(:before, :after, :added))
          result
        end

        def make_identifier(book, value)
          Identifier.create!(identifiable: book, identifier_type: :books_work_oclc_id, value: value)
        end

        def row(side, table, id)
          side.fetch(table, []).find { |candidate| candidate["id"] == id }
        end
      end
    end
  end
end
