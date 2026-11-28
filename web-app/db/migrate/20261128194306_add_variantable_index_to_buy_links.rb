class AddVariantableIndexToBuyLinks < ActiveRecord::Migration[8.1]
  # Books::Edition has_many :buy_links, dependent: :nullify looks rows up by
  # variantable on every edition delete.
  def change
    add_index :buy_links, [:variantable_type, :variantable_id]
  end
end
