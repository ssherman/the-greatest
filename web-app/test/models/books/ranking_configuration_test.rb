require "test_helper"

# == Schema Information
#
# Table name: ranking_configurations
#
#  id                                 :bigint           not null, primary key
#  algorithm_version                  :integer          default(1), not null
#  apply_list_dates_penalty           :boolean          default(TRUE), not null
#  archived                           :boolean          default(FALSE), not null
#  bonus_pool_percentage              :decimal(10, 2)   default(3.0), not null
#  description                        :text
#  exponent                           :decimal(10, 2)   default(3.0), not null
#  global                             :boolean          default(TRUE), not null
#  inherit_penalties                  :boolean          default(TRUE), not null
#  last_refresh_error                 :text
#  last_refreshed_at                  :datetime
#  list_limit                         :integer
#  max_list_dates_penalty_age         :integer          default(50)
#  max_list_dates_penalty_percentage  :integer          default(80)
#  min_list_weight                    :integer          default(1), not null
#  name                               :string           not null
#  needs_refresh                      :boolean          default(FALSE), not null
#  primary                            :boolean          default(FALSE), not null
#  primary_mapped_list_cutoff_limit   :integer
#  published_at                       :datetime
#  refresh_requested_at               :datetime
#  refresh_status                     :integer          default("idle"), not null
#  secondary_mapped_list_cutoff_limit :integer
#  type                               :string           not null
#  typical_list_length                :integer
#  user_shared                        :boolean          default(FALSE), not null
#  voter_count_curve_exponent         :decimal(10, 2)   default(1.5), not null
#  voter_count_full_credit            :integer
#  year                               :integer
#  created_at                         :datetime         not null
#  updated_at                         :datetime         not null
#  inherited_from_id                  :bigint
#  primary_mapped_list_id             :bigint
#  secondary_mapped_list_id           :bigint
#  user_id                            :bigint
#
# Indexes
#
#  index_ranking_configurations_on_books_year                (year) UNIQUE WHERE (((type)::text = 'Books::RankingConfiguration'::text) AND global AND (NOT archived) AND (year IS NOT NULL))
#  index_ranking_configurations_on_inherited_from_id         (inherited_from_id)
#  index_ranking_configurations_on_primary_mapped_list_id    (primary_mapped_list_id)
#  index_ranking_configurations_on_secondary_mapped_list_id  (secondary_mapped_list_id)
#  index_ranking_configurations_on_type_and_global           (type,global)
#  index_ranking_configurations_on_type_and_primary          (type,primary)
#  index_ranking_configurations_on_type_and_user_id          (type,user_id)
#  index_ranking_configurations_on_user_id                   (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (inherited_from_id => ranking_configurations.id)
#  fk_rails_...  (primary_mapped_list_id => lists.id)
#  fk_rails_...  (secondary_mapped_list_id => lists.id)
#  fk_rails_...  (user_id => users.id)
#
module Books
  class RankingConfigurationTest < ActiveSupport::TestCase
    test "ranking_archive_class is Books::RankingArchive" do
      assert_equal ::Books::RankingArchive, ranking_configurations(:books_global).ranking_archive_class
    end

    test "ranking_archive_class is nil for another media type" do
      assert_nil ranking_configurations(:music_albums_global).ranking_archive_class
    end

    test "has_many ranking_archives" do
      assert_includes ranking_configurations(:books_global).ranking_archives, ranking_archives(:books_january_2027)
    end

    test "year_ranking_for finds the live global ranking for a year" do
      assert_equal ranking_configurations(:books_year_2025), Books::RankingConfiguration.year_ranking_for(2025)
      assert_nil Books::RankingConfiguration.year_ranking_for(1999)
    end

    test "year_ranking_for ignores an archived year ranking" do
      ranking_configurations(:books_year_2025).update_column(:archived, true)

      assert_nil Books::RankingConfiguration.year_ranking_for(2025)
    end

    test "year_rankings is on the base class and scoped by STI" do
      assert_includes ::RankingConfiguration.year_rankings, ranking_configurations(:books_year_2025)
      assert_includes Books::RankingConfiguration.year_rankings, ranking_configurations(:books_year_2025)
      assert_not_includes Books::RankingConfiguration.year_rankings, ranking_configurations(:books_global)
      assert_not_includes Games::RankingConfiguration.year_rankings, ranking_configurations(:books_year_2025)
    end

    test "year_ranking? is true for a live year ranking only" do
      assert ranking_configurations(:books_year_2025).year_ranking?
      assert_not ranking_configurations(:books_global).year_ranking?
    end

    test "public_year_rankings needs an active list and a ranked item with a rank" do
      empty = Books::RankingConfiguration.create!(name: "Empty 2031", global: true, year: 2031, min_list_weight: 1)
      inactive_only = Books::RankingConfiguration.create!(name: "Inactive 2032", global: true, year: 2032, min_list_weight: 1)
      RankedList.create!(ranking_configuration: inactive_only, list: Books::List.create!(name: "Approved only", status: :approved))
      unranked = Books::RankingConfiguration.create!(name: "Unranked 2033", global: true, year: 2033, min_list_weight: 1)
      RankedList.create!(ranking_configuration: unranked, list: Books::List.create!(name: "Active unranked", status: :active))
      full = Books::RankingConfiguration.create!(name: "Full 2034", global: true, year: 2034, min_list_weight: 1)
      RankedList.create!(ranking_configuration: full, list: Books::List.create!(name: "Active full", status: :active))
      RankedItem.create!(ranking_configuration: full, item: books_books(:war_and_peace), rank: 1)
      RankedItem.create!(ranking_configuration: unranked, item: books_books(:war_and_peace), rank: nil)

      result = Books::RankingConfiguration.public_year_rankings

      assert_includes result, full
      assert_not_includes result, empty
      assert_not_includes result, inactive_only
      assert_not_includes result, unranked
      assert_equal result.map(&:year).sort.reverse, result.map(&:year)
    end

    test "the database allows one live global books ranking per year" do
      duplicate = Books::RankingConfiguration.new(name: "Dupe 2025", global: true, year: 2025, min_list_weight: 1)
      assert_raises(ActiveRecord::RecordNotUnique) { duplicate.save!(validate: false) }

      archived = Books::RankingConfiguration.new(name: "Old 2025", global: true, year: 2025, archived: true, min_list_weight: 1)
      assert archived.save!(validate: false)

      games = Games::RankingConfiguration.new(name: "Games 2025", global: true, year: 2025, min_list_weight: 1)
      assert games.save!(validate: false)
    end
  end
end
