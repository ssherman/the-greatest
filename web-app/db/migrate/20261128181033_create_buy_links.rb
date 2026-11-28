class CreateBuyLinks < ActiveRecord::Migration[8.1]
  def change
    create_table :buy_links do |t|
      t.references :purchasable, polymorphic: true, null: false, index: false
      t.integer :store, null: false
      t.string :code
      t.integer :status, null: false, default: 0
      t.datetime :checked_at
      t.string :legacy_code
      t.string :pinned_code
      t.boolean :hidden, null: false, default: false
      t.references :variantable, polymorphic: true, index: false

      t.timestamps
    end

    add_index :buy_links, [:purchasable_type, :purchasable_id, :store], unique: true, name: "index_buy_links_on_purchasable_and_store"
    add_index :buy_links, [:store, :status, :checked_at]
  end
end
