class AddUserListUsersCountToBooksBooks < ActiveRecord::Migration[8.1]
  # CONCURRENTLY cannot run inside a transaction. books_books is a live table
  # (~164k rows); a plain CREATE INDEX would block writes while it builds.
  disable_ddl_transaction!

  # Distinct users with the book on any of their lists. Computing it per query
  # means aggregating ~3.3M user_list_items rows (1.4 s), so Services::Books::
  # UserListCounts stores it per book once a day. A constant default is a
  # metadata-only change in Postgres 17: no table rewrite.
  def up
    add_column :books_books, :user_list_users_count, :integer, null: false, default: 0, if_not_exists: true
    add_index :books_books, :user_list_users_count, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :books_books, :user_list_users_count, algorithm: :concurrently, if_exists: true
    remove_column :books_books, :user_list_users_count, if_exists: true
  end
end
