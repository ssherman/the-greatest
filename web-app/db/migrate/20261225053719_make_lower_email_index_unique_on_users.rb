class MakeLowerEmailIndexUniqueOnUsers < ActiveRecord::Migration[8.1]
  # One account per address. The model's uniqueness validation is a
  # read-then-write check, so two first sign-ins at once could both pass it.
  #
  # Not CONCURRENTLY, on purpose: a concurrent unique build that hits a
  # duplicate leaves an INVALID index behind, while this either succeeds or
  # changes nothing. The lock lasts one scan of ~72k rows, and it runs while the
  # web container is restarting anyway.
  #
  # Duplicates must be cleared before this deploys: a failed migration stops the
  # web container from booting. The check only makes the cause readable.
  def up
    duplicates = select_value(<<~SQL.squish)
      SELECT count(*) FROM (
        SELECT 1 FROM users WHERE email IS NOT NULL GROUP BY lower(email) HAVING count(*) > 1
      ) groups
    SQL
    raise "#{duplicates} emails are held by more than one user; clear them first" if duplicates.positive?

    remove_index :users, name: "index_users_on_lower_email"
    add_index :users, "LOWER(email)", unique: true, name: "index_users_on_lower_email"
  end

  def down
    remove_index :users, name: "index_users_on_lower_email"
    add_index :users, "LOWER(email)", name: "index_users_on_lower_email"
  end
end
