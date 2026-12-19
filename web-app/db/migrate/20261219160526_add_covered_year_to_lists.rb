class AddCoveredYearToLists < ActiveRecord::Migration[8.1]
  def change
    add_column :lists, :covered_year, :integer
    add_index :lists, :covered_year

    # One live books year ranking per year, enforced by the database: the
    # placement service finds "the" ranking for a year, so two would make that
    # lookup ambiguous. Archived rankings and other domains are exempt.
    add_index :ranking_configurations, :year,
      unique: true,
      where: "type = 'Books::RankingConfiguration' AND global AND NOT archived AND year IS NOT NULL",
      name: "index_ranking_configurations_on_books_year"
  end
end
