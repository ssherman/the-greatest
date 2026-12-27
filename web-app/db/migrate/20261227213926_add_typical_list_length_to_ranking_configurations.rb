class AddTypicalListLengthToRankingConfigurations < ActiveRecord::Migration[8.1]
  def change
    add_column :ranking_configurations, :typical_list_length, :integer
  end
end
