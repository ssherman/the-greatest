# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    class UserListCountsTest < ActiveSupport::TestCase
      setup do
        @book = books_books(:war_and_peace)
        @other_book = books_books(:got)
        UserListItem.where(listable_type: "Books::Book", listable_id: [@book.id, @other_book.id]).delete_all
        ::Books::Book.where(id: [@book.id, @other_book.id]).update_all(user_list_users_count: 0)
      end

      def add(book, list)
        UserListItem.create!(user_list: list, listable: book)
      end

      test "counts distinct users, not list items" do
        add(@book, user_lists(:regular_user_books_favorites))
        add(@book, user_lists(:regular_user_books_read))
        other_user_list = ::Books::UserList.create!(user: users(:admin_user), name: "Mine", list_type: :favorites)
        add(@book, other_user_list)

        result = UserListCounts.call

        assert result.success?
        assert_equal 2, @book.reload.user_list_users_count
        assert_equal 0, @other_book.reload.user_list_users_count
      end

      test "a book removed from its only list drops back to zero" do
        item = add(@book, user_lists(:regular_user_books_favorites))
        UserListCounts.call
        assert_equal 1, @book.reload.user_list_users_count

        item.destroy!
        result = UserListCounts.call

        assert_equal 0, @book.reload.user_list_users_count
        assert_operator result.data[:updated], :>=, 1
      end

      # insert_all bypasses the listable-type compatibility validation on purpose:
      # the row's listable_id collides with the book's id, and only the
      # listable_type filter in the SQL keeps it from counting.
      def add_colliding_album_item
        UserListItem.insert_all([{
          user_list_id: user_lists(:regular_user_music_albums_listened).id,
          listable_type: "Music::Album", listable_id: @book.id, position: 1,
          created_at: Time.current, updated_at: Time.current
        }])
      end

      test "a music album item with a book's id never raises that book's count" do
        add_colliding_album_item

        UserListCounts.call

        assert_equal 0, @book.reload.user_list_users_count
      end

      test "a music album item does not keep a book's stale count alive" do
        add_colliding_album_item
        @book.update_column(:user_list_users_count, 3)

        UserListCounts.call

        assert_equal 0, @book.reload.user_list_users_count
      end

      test "a second call with nothing changed updates nothing" do
        add(@book, user_lists(:regular_user_books_favorites))
        UserListCounts.call

        result = UserListCounts.call

        assert_equal 0, result.data[:updated]
      end
    end
  end
end
