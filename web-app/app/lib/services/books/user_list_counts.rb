# frozen_string_literal: true

module Services
  module Books
    # Stores, on each book, how many distinct users have it on any of their lists
    # (books_books.user_list_users_count). The aggregate over user_list_items takes
    # over a second in production, so it is refreshed daily rather than computed
    # per query; the Amazon refresh uses it to visit the most-listed books first.
    #
    # Two set-based UPDATEs, each touching only rows whose value changes, so a
    # second run with nothing new writes nothing.
    class UserListCounts
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      SET_COUNTS_SQL = <<~SQL.squish
        UPDATE books_books
        SET user_list_users_count = counts.users_count
        FROM (
          SELECT uli.listable_id AS book_id, COUNT(DISTINCT ul.user_id) AS users_count
          FROM user_list_items uli
          JOIN user_lists ul ON ul.id = uli.user_list_id
          WHERE uli.listable_type = 'Books::Book'
          GROUP BY uli.listable_id
        ) counts
        WHERE books_books.id = counts.book_id
          AND books_books.user_list_users_count IS DISTINCT FROM counts.users_count
      SQL

      ZERO_REMOVED_SQL = <<~SQL.squish
        UPDATE books_books
        SET user_list_users_count = 0
        WHERE user_list_users_count <> 0
          AND NOT EXISTS (
            SELECT 1 FROM user_list_items uli
            WHERE uli.listable_type = 'Books::Book' AND uli.listable_id = books_books.id
          )
      SQL

      def self.call
        new.call
      end

      def call
        connection = ::Books::Book.connection
        updated = connection.exec_update(SET_COUNTS_SQL, "UserListCounts set") +
          connection.exec_update(ZERO_REMOVED_SQL, "UserListCounts zero")
        Result.new(success?: true, data: {updated: updated}, errors: [])
      end
    end
  end
end
