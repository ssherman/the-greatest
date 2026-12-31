class AddAppTokenToSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :sessions, :token_digest, :string
    add_column :sessions, :client, :integer, null: false, default: 0
    add_index :sessions, :token_digest, unique: true, where: "token_digest IS NOT NULL"
  end
end
