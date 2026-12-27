require "test_helper"

module Services
  module Books
    class UndoMergeTest < ActiveSupport::TestCase
      include BookSubmissionReviewHelper

      TYPE = "Books::Book"

      setup do
        @source = books_books(:crime_and_punishment)
        @target = books_books(:war_and_peace)
        ::Books::PurgeShowPagesJob.stubs(:perform_async)
        ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        ::Services::RankingConfigurations::RequestRefresh.stubs(:call_for_ids)
      end

      test "undo of a book submission merge restores the provisional book and its submissions" do
        stub_review_side_effects
        admin = users(:admin_user)
        submission = lease(reviewable_submission(user: users(:regular_user)))
        other = reviewable_submission(user: users(:editor_user), book: submission.book, review_status: :not_needed)
        provisional = submission.book
        target = ::Books::Book.create!(title: "The Catalog Copy")

        merged = BookSubmissions::Merge.call(submission: submission, target_id: target.id, user: admin, via: "api",
          lease_token: BookSubmissionReviewHelper::TOKEN, note: "Same book", sources: ["https://example.com/proof"])
        assert merged.success?, merged.errors.inspect
        assert_not ::Books::Book.exists?(provisional.id)

        result = UndoMerge.call(item_type: TYPE, source_id: provisional.id, note: "wrong merge")

        assert result.success?, result.errors.inspect
        assert ::Books::Book.find(provisional.id).provisional?
        assert_equal [provisional.id, provisional.id], [submission, other].map { |row| row.reload.book_id }
        assert_equal ["pending", "not_needed"], [submission, other].map { |row| row.review_status }
      end

      test "captured rows are locked before they are read or written" do
        entry = UserListItem.create!(user_list: user_lists(:regular_user_books_read), listable: @source)
        assert ::Books::Book::Merger.call(source: @source, target: @target).success?

        statements = []
        callback = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] if payload[:name] == "UndoMerge" }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          assert UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "wrong merge").success?
        end

        locks = statements.each_index.select { |i| statements[i].include?("FOR UPDATE") }
        writes = statements.each_index.select { |i| statements[i].match?(/\A\s*(UPDATE|INSERT|DELETE)/) }
        assert locks.any? { |i| statements[i].include?("user_list_items") && statements[i].include?(entry.id.to_s) }
        assert locks.max < writes.min, "every lock is taken before the first write"
      end

      test "round trip restores both books" do
        # The buy link sync after the merge's commit and after the undo's writes rows
        # for whichever book it syncs: work done since the merge, which undo keeps.
        ::Services::Books::BuyLinks::Sync.stubs(:call).returns(stub(success?: true))
        build_rows_in_every_table
        before_dump = dump([@source.id, @target.id])

        merge!(@source, @target)
        result = undo!

        assert result.success?, result.errors.inspect
        assert_equal [], result.data[:report]["held_back"]
        assert_same_rows before_dump, dump([@source.id, @target.id])
      end

      test "undo deletes the redirects and dismisses the pair" do
        DuplicateCandidate.create!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last, source: :agent,
          lease_token: "tok", lease_expires_at: 1.hour.from_now, claimed_by_id: users(:admin_user).id)
        merge!(@source, @target)

        Current.set(acting_user: users(:admin_user), acting_via: "api") { undo!(note: "not the same book") }

        row = DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last)
        assert row.not_duplicate?
        assert_equal ["not the same book", users(:admin_user).id, "api"], [row.resolution_note, row.resolved_by_id, row.resolved_via]
        assert_not_nil row.resolved_at
        assert_equal [nil, nil, nil], [row.lease_token, row.lease_expires_at, row.claimed_by_id]
        assert_not RecordRedirect.exists?(item_type: TYPE, from_id: @source.id)
      end

      test "same_work puts the pair back in the queue instead of dismissing it" do
        DuplicateCandidate.create!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last, source: :agent,
          lease_token: "tok", lease_expires_at: 1.hour.from_now, claimed_by_id: users(:admin_user).id)
        merge!(@source, @target)

        result = Current.set(acting_user: users(:admin_user), acting_via: "api") do
          UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "merged the wrong way round", same_work: true)
        end

        assert result.success?, result.errors.inspect
        row = DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last)
        assert row.pending?
        assert_equal [nil, nil, nil, nil], [row.resolved_at, row.resolved_by_id, row.resolved_via, row.resolution_note]
        assert_equal [nil, nil, nil], [row.lease_token, row.lease_expires_at, row.claimed_by_id]
        assert_equal "merged the wrong way round", ::Books::MergeSnapshot.find_by!(source_id: @source.id).undo_note
      end

      test "same_work returns a pair that had gone to a person to the agent queue" do
        DuplicateCandidate.create!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last, source: :agent,
          claims: 3, needs_human_at: 1.hour.ago, needs_human_reason: "kept being refused")
        merge!(@source, @target)

        assert UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "wrong way round", same_work: true).success?

        row = DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last)
        assert_equal [0, nil, nil], [row.claims, row.needs_human_at, row.needs_human_reason]
        assert_includes ::Services::DuplicateCandidates::Queue.claimable(:books).pluck(:id), row.id
      end

      test "same_work creates no pair when the merge had none" do
        merge!(@source, @target)

        assert UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "wrong way round", same_work: true).success?

        assert_not DuplicateCandidate.exists?(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last)
      end

      test "a pair an undo run through the API creates is raised by an agent" do
        merge!(@source, @target)

        Current.set(acting_user: users(:admin_user), acting_via: "api") { undo!(note: "wrong merge") }

        assert DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last).raised_by_agent?
      end

      test "undo of a merge outside the queue records a not_duplicate pair" do
        merge!(@source, @target)

        undo!(note: "wrong merge")

        row = DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last)
        assert row.not_duplicate?
        assert row.raised_by_human?
        assert_equal "wrong merge", row.resolution_note
      end

      test "the snapshot is marked undone with the note and the report" do
        merge!(@source, @target)
        snapshot = ::Books::MergeSnapshot.live.sole

        Current.set(acting_user: users(:admin_user)) { @result = undo!(note: "oops") }

        snapshot.reload
        assert_not_nil snapshot.undone_at
        assert_equal [users(:admin_user).id, "oops"], [snapshot.undone_by_id, snapshot.undo_note]
        assert_equal @result.data[:report], snapshot.undo_report
        assert_equal [@source.id, @target.id], [@result.data[:restored].id, @result.data[:survivor].id]
      end

      test "a redirect from the survivor that the merge deleted is not put back" do
        RecordRedirect.create!(item_type: TYPE, from_id: @target.id, to_id: books_books(:got).id)
        merge!(@source, @target)

        result = undo!

        assert result.success?
        assert_not RecordRedirect.exists?(item_type: TYPE, from_id: @target.id)
        assert_equal [], result.data[:report]["held_back"]
      end

      test "chained merges keep the later merge's work" do
        later = ::Books::Book.create!(title: "Prestupleniye i nakazaniye", first_published_year: 1800)
        later_identifier = Identifier.create!(identifiable: later, identifier_type: :books_work_oclc_id, value: "777")
        merge!(@source, @target)
        merge!(later, @target)

        result = undo!

        assert result.success?, result.errors.inspect
        @target.reload
        assert_includes @target.alternate_titles, "Prestupleniye i nakazaniye"
        assert_not_includes @target.alternate_titles, "Crime and Punishment"
        assert_equal 1800, @target.first_published_year
        assert_equal @target.id, later_identifier.reload.identifiable_id
        assert held_back?(result, "table" => "books_books", "column" => "first_published_year", "reason" => "changed_since")
      end

      test "an edit after the merge is kept and reported" do
        merge!(@source, @target)
        @target.reload.update!(first_published_year: 1850)

        result = undo!

        assert_equal 1850, @target.reload.first_published_year
        assert held_back?(result, "table" => "books_books", "id" => @target.id, "column" => "first_published_year",
          "reason" => "changed_since", "current" => 1850, "would_restore" => 1869)
      end

      test "a row moved by the merge and edited since moves back with the edit" do
        entry = reader_entry(user_lists(:regular_user_books_read), @source, completed_on: Date.new(2024, 1, 1))
        merge!(@source, @target)
        entry.reload.update!(completed_on: Date.new(2025, 2, 2))

        result = undo!

        entry.reload
        assert_equal [@source.id, Date.new(2025, 2, 2)], [entry.listable_id, entry.completed_on]
        assert_not held_back?(result, "table" => "user_list_items", "id" => entry.id)
      end

      test "a reader entry added to the survivor after the merge stays on the survivor" do
        merge!(@source, @target)
        entry = reader_entry(user_lists(:regular_user_books_read), @target)

        undo!

        assert_equal @target.id, entry.reload.listable_id
      end

      test "a row the merge created and changed since is kept and reported" do
        category = ::Books::Category.create!(name: "Russian Realism", category_type: :subject)
        CategoryItem.create!(category: category, item: @source, source: :ai)
        merge!(@source, @target)
        copied = CategoryItem.find_by!(category: category, item: @target)
        copied.update!(source: :admin)

        result = undo!

        assert CategoryItem.exists?(copied.id)
        assert held_back?(result, "table" => "category_items", "id" => copied.id, "column" => nil, "reason" => "changed_since")
      end

      test "a reinsert that hits a unique index is held back and the rest goes on" do
        target = ::Books::Book.create!(title: "Fresh")
        ::Books::BookCountry.create!(book: target, country: books_countries(:unknown))
        moved = ::Books::BookCountry.create!(book: @source, country: books_countries(:japanese))
        merge!(@source, target)
        ::Books::BookCountry.create!(book: target, country: books_countries(:unknown))

        result = undo!

        assert result.success?, result.errors.inspect
        assert_equal @source.id, moved.reload.book_id
        assert held_back?(result, "table" => "books_book_countries", "column" => nil, "reason" => "unique_clash")
      end

      test "a deleted row whose id was taken since is held back" do
        dropped = reader_entry(user_lists(:regular_user_books_favorites), @source)
        merge!(@source, @target)
        UserListItem.create!(id: dropped.id, user_list: user_lists(:regular_user_books_read), listable: @target)

        result = undo!

        assert_equal @target.id, UserListItem.find(dropped.id).listable_id
        assert held_back?(result, "table" => "user_list_items", "id" => dropped.id, "reason" => "unique_clash")
      end

      test "a survivor row deleted since the merge is held back as gone" do
        list = lists(:another_list)
        survivor_row = ListItem.create!(list: list, listable: @target, position: 1, verified: false)
        ListItem.create!(list: list, listable: @source, position: 2, verified: true)
        merge!(@source, @target)
        survivor_row.reload.destroy!

        result = undo!

        assert result.success?
        assert held_back?(result, "table" => "list_items", "id" => survivor_row.id, "reason" => "gone")
      end

      test "merge, undo, merge again, undo again" do
        merge!(@source, @target)
        assert undo!.success?

        merge!(::Books::Book.find(@source.id), @target.reload)
        result = undo!

        assert result.success?, result.errors.inspect
        assert ::Books::Book.exists?(@source.id)
        assert_equal 2, ::Books::MergeSnapshot.where(source_id: @source.id).where.not(undone_at: nil).count
      end

      test "refuses an undone snapshot" do
        merge!(@source, @target)
        undo!
        merge_snapshot_count = ::Books::MergeSnapshot.count
        books = ::Books::Book.count

        result = undo!

        assert_not result.success?
        assert_equal :not_found, result.data[:reason]
        assert_equal [books, merge_snapshot_count], [::Books::Book.count, ::Books::MergeSnapshot.count]
      end

      test "refuses when the survivor is gone" do
        merge!(@source, @target)
        ::Books::Book.find(@target.id).destroy!
        books = ::Books::Book.count

        result = undo!

        assert_not result.success?
        assert_equal :survivor_gone, result.data[:reason]
        assert_equal books, ::Books::Book.count
        assert ::Books::MergeSnapshot.live.exists?(source_id: @source.id)
      end

      test "refuses when the source id is taken" do
        merge!(@source, @target)
        ::Books::Book.create!(id: @source.id, title: "Squatter")

        result = undo!

        assert_not result.success?
        assert_equal :source_taken, result.data[:reason]
        assert_equal "Squatter", ::Books::Book.find(@source.id).title
        assert ::Books::MergeSnapshot.live.exists?(source_id: @source.id)
      end

      test "a source row refused for a foreign key says so, not that a value is taken" do
        merge!(@source, @target)
        ::Books::Book.stubs(:exists?).returns(false)
        Services::Books::UndoMerge::Restore.stubs(:call).returns({"held_back" => [
          {"table" => "books_books", "id" => @source.id, "column" => nil, "reason" => "gone"}
        ]})

        result = undo!

        assert_not result.success?
        assert_equal :source_taken, result.data[:reason]
        assert_no_match(/unique/, result.errors.first)
        assert_match(/a record it depends on no longer exists/, result.errors.first)
      end

      test "a dry run inside a caller's transaction still changes nothing" do
        merge!(@source, @target)
        result = nil

        ActiveRecord::Base.transaction do
          result = UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "check", dry_run: true)
        end

        assert result.success?
        assert_not ::Books::Book.exists?(@source.id)
        assert ::Books::MergeSnapshot.live.exists?(source_id: @source.id)
      end

      test "the report does not claim a kept value for the pair row the undo overwrites" do
        pair_row = DuplicateCandidate.create!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last, source: :agent)
        merge!(@source, @target)
        DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last)
          .update!(resolved_at: 1.day.from_now)

        result = undo!

        assert result.success?, result.errors.inspect
        assert DuplicateCandidate.find(pair_row.id).not_duplicate?
        assert_equal [], result.data[:report]["held_back"].select { |entry| entry["table"] == "duplicate_candidates" }
      end

      test "a dry run returns the report and changes nothing" do
        DuplicateCandidate.create!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last, source: :agent)
        merge!(@source, @target)
        pair_before = DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last).attributes
        ::Services::Books::UndoMerge::FollowUps.expects(:call).never

        result = UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "check", dry_run: true)

        assert result.success?
        assert_nil result.data[:restored]
        assert_operator result.data[:report]["reinserted"].fetch("books_books"), :>=, 1
        assert_not ::Books::Book.exists?(@source.id)
        assert ::Books::MergeSnapshot.live.exists?(source_id: @source.id)
        assert_equal pair_before, DuplicateCandidate.find_by!(item_type: TYPE, item_a_id: pair.first, item_b_id: pair.last).attributes
      end

      test "the dry run's report equals the real run's" do
        build_rows_in_every_table
        merge!(@source, @target)
        @target.reload.update!(first_published_year: 1850)

        dry = UndoMerge.call(item_type: TYPE, source_id: @source.id, note: "check", dry_run: true)
        real = undo!

        assert_equal real.data[:report], dry.data[:report]
      end

      test "follow-ups recount country and category counters" do
        country = books_countries(:japanese)
        ::Books::BookCountry.create!(book: @source, country: country)
        ::Books::BookCountry.create!(book: @target, country: books_countries(:unknown))
        category = ::Books::Category.create!(name: "Russian Realism", category_type: :genre)
        CategoryItem.create!(category: category, item: @source)
        merge!(@source, @target)

        undo!

        assert_equal ::Books::BookCountry.where(country: country).count, country.reload.book_count
        unknown = books_countries(:unknown)
        assert_equal ::Books::BookCountry.where(country: unknown).count, unknown.reload.book_count
        assert_equal CategoryItem.where(category: category).count, category.reload.item_count
      end

      test "follow-ups reindex both books" do
        merge!(@source, @target)

        undo!

        [@source.id, @target.id].each do |id|
          assert SearchIndexRequest.exists?(parent_type: TYPE, parent_id: id, action: "index_item"), "no index request for #{id}"
        end
      end

      test "a failing follow-up is logged and the undo still succeeds" do
        merge!(@source, @target)
        ::Services::Books::BuyLinks::Sync.stubs(:call).raises(StandardError, "boom")

        result = undo!

        assert result.success?
        assert ::Books::Book.exists?(@source.id)
      end

      private

      def pair = [@source.id, @target.id].minmax

      def merge!(source, target)
        result = ::Books::Book::Merger.call(source: source, target: target)
        assert result.success?, result.errors.inspect
        result
      end

      def undo!(note: "undo")
        UndoMerge.call(item_type: TYPE, source_id: @source.id, note: note)
      end

      def held_back?(result, expected)
        result.data[:report]["held_back"].any? { |entry| entry.slice(*expected.keys) == expected }
      end

      def reader_entry(user_list, book, completed_on: nil)
        UserListItem.create!(user_list: user_list, listable: book, completed_on: completed_on)
      end

      # Fails with only the rows that differ, per table, column by column.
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

      # Every row both scopes reach for both books, without updated_at, and without
      # the pair row itself (undo sets it to not_duplicate on purpose; asserted apart).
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

      # The source carries a row in each table the merger handles, with a collision
      # wherever the merger has a collision rule.
      def build_rows_in_every_table
        @source.update!(word_count: 211_000, first_published_year: 1866)

        ::Books::Edition.create!(book: @source, title: "Pevear translation")

        Identifier.create!(identifiable: @source, identifier_type: :books_work_oclc_id, value: "424242", source: :worldcat)
        Identifier.create!(identifiable: @source, identifier_type: :books_work_isbn10, value: "0140449132", source: :open_library)
        Identifier.create!(identifiable: @target, identifier_type: :books_work_isbn10, value: "0140449132", source: :legacy)

        ListItem.create!(list: lists(:basic_list), listable: @source, position: 3)
        ListItem.create!(list: lists(:another_list), listable: @target, position: 1, verified: false)
        ListItem.create!(list: lists(:another_list), listable: @source, position: 2, verified: true)

        reader_entry(user_lists(:regular_user_books_read), @source, completed_on: Date.new(2024, 1, 1))
        reader_entry(user_lists(:regular_user_books_favorites), @source)

        Review.create!(user: users(:admin_user), reviewable: @source, rating: 4)

        Description.create!(describable: @source, kind: :blurb, locale: "en", source: :manual, content: "Moved.", rank: :preferred)
        Description.create!(describable: @target, kind: :blurb, locale: "en", source: :ai_generated, content: "Target's.", rank: :preferred)
        Description.create!(describable: @source, kind: :blurb, locale: "en", source: :ai_generated, content: "Dropped.")

        category = ::Books::Category.create!(name: "Russian Realism", category_type: :genre)
        CategoryItem.create!(category: category, item: @source)

        ::Books::BookCountry.create!(book: @source, country: books_countries(:japanese))
        ::Books::BookCountry.create!(book: @target, country: books_countries(:unknown))

        ::Books::SeriesBook.create!(series: books_series(:asoiaf), book: @target, position: 9)

        ::Books::BookRelationship.create!(book: @source, related_book: books_books(:got), relation_type: :related_to)
        ::Books::BookRelationship.create!(book: @source, related_book: @target, relation_type: :related_to)

        attach_image(@target, primary: true)
        attach_image(@source, primary: true)

        ::Correction.create!(correctable: @source, notes: nil, correction_fields_attributes: [
          {field_name: "first_published_year", old_value: 1866, new_value: 1867}
        ])
        ClearedField.create!(clearable: @source, field_name: "subtitle", cleared_via: :api)

        RankedItem.create!(item: @source, ranking_configuration: ranking_configurations(:books_global), rank: 5)

        other = books_books(:got)
        DuplicateCandidate.create!(item_type: TYPE, item_a_id: [other.id, @source.id].min, item_b_id: [other.id, @source.id].max,
          source: :agent)
        RecordRedirect.create!(item_type: TYPE, from_id: books_books(:clash).id, to_id: @source.id)
      end

      def attach_image(book, primary:)
        book.images.create!(primary: primary) do |image|
          image.file.attach(io: StringIO.new("fake image data"), filename: "cover.jpg", content_type: "image/jpeg")
        end
      end
    end
  end
end
