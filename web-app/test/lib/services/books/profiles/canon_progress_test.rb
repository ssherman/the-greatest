require "test_helper"

module Services
  module Books
    module Profiles
      class CanonProgressTest < ActiveSupport::TestCase
        setup do
          @ranking = ranking_configurations(:books_global)
          @reader = users(:profile_reader)
          # Fixture read lists would join the comparison group; each test builds its own.
          UserListItem.where(listable_type: "Books::Book").delete_all
          @b1, @b2, @b3, @b4, @b5, @b6, @b7 = %i[war_and_peace crime_and_punishment got clash
            of_mice_and_men cannery_row combo_steinbeck].map { |name| books_books(name) }
        end

        test "counts the reader's read books in each qualifying tier, smallest first" do
          rank(@b1, @b2, @b3, @b4)
          read(@reader, @b1, @b3, @b4)

          assert_equal [[2, 1], [4, 3]], call(tiers: [2, 4]).tiers.map { |tier| [tier.size, tier.read] }
        end

        test "a tier larger than the ranking is dropped, and no qualifying tier gives nil data" do
          rank(@b1, @b2, @b3)

          assert_equal [2], call(tiers: [2, 4]).tiers.map(&:size)
          assert_nil call(tiers: [4])
        end

        test "nil data when there is no default primary ranking" do
          rank(@b1, @b2)
          @ranking.update_columns(primary: false)

          assert_nil call(tiers: [2])
        end

        test "unranked items are ignored and the tier is the first N by rank" do
          rank(@b1, @b2)
          RankedItem.create!(ranking_configuration: @ranking, item: @b3, rank: nil)
          read(@reader, @b3)

          assert_equal 0, call(tiers: [2]).tiers.first.read
        end

        test "items from another ranking configuration are ignored" do
          rank(@b1, @b2)
          RankedItem.create!(ranking_configuration: ranking_configurations(:books_user), item: @b3, rank: 1)
          read(@reader, @b3)

          assert_equal [2, 0], call(tiers: [2]).tiers.first.then { |tier| [tier.size, tier.read] }
        end

        test "complete? when every book in the tier is read" do
          rank(@b1, @b2)
          read(@reader, @b1, @b2)

          assert call(tiers: [2]).tiers.first.complete?
          assert_not call(tiers: [2]).tiers.first.then { |tier| tier.read.zero? }
        end

        test "any_read? is false when nothing in any tier is read" do
          rank(@b1, @b2)
          read(@reader, @b5)

          assert_not call(tiers: [2]).any_read?
        end

        test "percentile counts comparison readers who have read none of the tier" do
          rank(@b1, @b2)
          read(@reader, @b1)
          others(4).each { |user| read(user, @b5) }

          # group = 5 readers, 4 of them with strictly fewer than 1 → 80
          assert_equal 80, call(tiers: [2], min_books: 1).tiers.first.percentile
        end

        test "readers below min_books are not compared, and an empty group gives no percentile" do
          rank(@b1, @b2)
          read(@reader, @b1)
          others(4).each { |user| read(user, @b5) }

          assert_nil call(tiers: [2], min_books: 2).tiers.first.percentile
        end

        test "a reader ahead of the whole group reads 99, not 100" do
          rank(@b1, @b2)
          read(@reader, @b1)
          others(3).each { |user| read(user, @b5, @b6) }

          # the reader has 1 book, below min_books: 2, so the group is the 3 others, all at 0
          assert_equal 99, call(tiers: [2], min_books: 2).tiers.first.percentile
        end

        test "no percentile when the reader has read none of the tier" do
          rank(@b1, @b2)
          read(@reader, @b5)
          others(2).each { |user| read(user, @b6) }

          assert_nil call(tiers: [2], min_books: 1).tiers.first.percentile
        end

        test "no percentile when nobody in the group has read fewer" do
          rank(@b1, @b2)
          read(@reader, @b1)
          others(2).each { |user| read(user, @b1) }

          assert_nil call(tiers: [2], min_books: 1).tiers.first.percentile
        end

        test "only books Read lists count, not other list types" do
          rank(@b1, @b2)
          read(@reader, @b1)
          add_to(others(1).first, :favorites, @b5)

          # the favorites-only user is not a reader, so the group is the reader alone → nil
          assert_nil call(tiers: [2], min_books: 1).tiers.first.percentile
        end

        test "the histogram is cached while the reader's own count stays live" do
          rank(@b1, @b2)
          read(@reader, @b1)
          others(1).each { |user| read(user, @b5) }

          with_memory_cache do
            histogram_queries = count_histogram_queries do
              @first = call(tiers: [2]).tiers.first
              read(@reader, @b2)
              @second = call(tiers: [2]).tiers.first
            end

            assert_equal [1, 2], [@first.read, @second.read]
            assert_equal 1, histogram_queries
          end
        end

        test "a failed histogram query hides the percentile instead of failing, and is not cached" do
          rank(@b1, @b2)
          read(@reader, @b1)
          others(1).each { |user| read(user, @b5) }
          ActiveRecord::Base.connection.stubs(:select_rows).raises(ActiveRecord::StatementInvalid, "canceling statement")

          with_memory_cache do
            tier = call(tiers: [2]).tiers.first
            assert_equal [1, nil], [tier.read, tier.percentile]

            ActiveRecord::Base.connection.unstub(:select_rows)
            assert_equal 50, call(tiers: [2]).tiers.first.percentile
          end
        end

        test "the default tiers are the top 100, 250, 500 and 1000" do
          rank_rows(1000)

          assert_equal [100, 250, 500, 1000], CanonProgress.call(user: @reader).data.tiers.map(&:size)
        end

        test "a ranking one book short of 1000 has no top 1000 tier" do
          rank_rows(999)

          assert_equal [100, 250, 500], CanonProgress.call(user: @reader).data.tiers.map(&:size)
        end

        test "a book only in the largest tier counts as started" do
          rank(@b1, @b2, @b3, @b4)
          read(@reader, @b4)

          progress = call(tiers: [2, 4])
          assert_equal [0, 1], progress.tiers.map(&:read)
          assert progress.any_read?
        end

        test "a cached histogram for fewer tiers does not hide a new tier's percentile" do
          rank(@b1, @b2, @b3, @b4)
          read(@reader, @b1)
          others(1).each { |user| read(user, @b5) }

          with_memory_cache do
            call(tiers: [2])
            assert_equal [50, 50], call(tiers: [2, 4]).tiers.map(&:percentile)
          end
        end

        test "returns a successful Result" do
          rank(@b1, @b2)
          result = CanonProgress.call(user: @reader, tiers: [2], min_books: 1)

          assert result.success?
          assert_equal [], result.errors
        end

        private

        def call(**opts)
          CanonProgress.call(user: @reader, min_books: 1, **opts).data
        end

        def rank(*books)
          books.each_with_index do |book, index|
            RankedItem.create!(ranking_configuration: @ranking, item: book, rank: index + 1)
          end
        end

        # Ranked rows with made-up book ids, for the full-size default tiers: the
        # service only ever reads the ids.
        def rank_rows(count)
          RankedItem.insert_all!((1..count).map do |rank|
            {ranking_configuration_id: @ranking.id, item_type: "Books::Book", item_id: 9_000_000_000 + rank, rank: rank}
          end)
        end

        def read(user, *books)
          books.each { |book| add_to(user, :read, book) }
        end

        def others(count)
          users = %i[regular_user editor_user password_user google_user contractor_user].first(count).map { |name| users(name) }
          raise ArgumentError, "only 5 other users" if users.size < count
          users
        end

        def add_to(user, type, book)
          list = ::Books::UserList.find_by(user: user, list_type: type) ||
            ::Books::UserList.create!(user: user, list_type: type, name: ::Books::UserList.default_list_name_for(type))
          list.user_list_items.create!(listable: book)
        end

        def count_histogram_queries
          count = 0
          callback = ->(*, payload) { count += 1 if payload[:sql].include?("ROW_NUMBER") }
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
          count
        end

        def with_memory_cache
          original = Rails.cache
          Rails.cache = ActiveSupport::Cache::MemoryStore.new
          yield
        ensure
          Rails.cache = original
        end
      end
    end
  end
end
