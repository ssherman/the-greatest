require "test_helper"

module Services
  module Books
    module MergeSnapshots
      class RecorderTest < ActiveSupport::TestCase
        setup do
          @source = books_books(:crime_and_punishment)
          @target = books_books(:war_and_peace)
          @recorder = Recorder.new(item_type: "Books::Book", source_id: @source.id, target_id: @target.id)
        end

        test "finish saves a snapshot with before, after and added" do
          @recorder.start
          category = ::Books::Category.create!(name: "Realism", category_type: :genre)
          copied = CategoryItem.create!(category: category, item: @target)
          @source.destroy!

          snapshot = @recorder.finish(affected_ranking_configuration_ids: [5, 6])

          assert snapshot.persisted?
          assert_equal [@source.id, @target.id].sort, snapshot.before["books_books"].map { |row| row["id"] }
          assert_equal [@target.id], snapshot.after["books_books"].map { |row| row["id"] }
          assert_equal [copied.id], snapshot.added["category_items"]
          assert_equal [5, 6], snapshot.affected_ranking_configuration_ids
        end

        test "a row both scopes reach is listed once" do
          relationship = ::Books::BookRelationship.create!(book: @source, related_book: @target, relation_type: :related_to)

          snapshot = record_without_changes

          ids = snapshot.before["books_book_relationships"].map { |row| row["id"] }
          assert_equal [relationship.id], ids
        end

        test "nothing is added when nothing changed" do
          assert_equal({}, record_without_changes.added)
        end

        test "the acting user and surface are recorded" do
          Current.set(acting_user: users(:admin_user), acting_via: "api") do
            snapshot = record_without_changes
            assert_equal users(:admin_user).id, snapshot.merged_by_id
            assert snapshot.merged_via_api?
          end
        end

        test "no acting user records nil" do
          snapshot = record_without_changes
          assert_nil snapshot.merged_by_id
          assert_nil snapshot.merged_via
        end

        private

        def record_without_changes
          @recorder.start
          @recorder.finish(affected_ranking_configuration_ids: [])
        end
      end
    end
  end
end
