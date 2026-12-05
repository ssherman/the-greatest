class AddVoterCountSettingsToRankingConfigurations < ActiveRecord::Migration[8.1]
  def change
    add_column :ranking_configurations, :voter_count_full_credit, :integer
    add_column :ranking_configurations, :voter_count_curve_exponent, :decimal, precision: 10, scale: 2, null: false, default: 1.5
  end
end
