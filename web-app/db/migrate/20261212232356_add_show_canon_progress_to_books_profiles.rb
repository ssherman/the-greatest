class AddShowCanonProgressToBooksProfiles < ActiveRecord::Migration[8.1]
  def change
    add_column :books_profiles, :show_canon_progress, :boolean, default: false, null: false
  end
end
