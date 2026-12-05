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

      test "a music album item never touches a book" do
        album = music_albums(:dark_side_of_the_moon)
        album.id.then do |id|
          ::Books::Book.where(id: id).update_all(user_list_users_count: 0)
        end
        UserListItem.create!(user_list: user_lists(:regular_user_music_albums_listened), listable: album)

        UserListCounts.call

        assert_equal 0, ::Books::Book.where(id: album.id).pick(:user_list_users_count).to_i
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
