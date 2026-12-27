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
  class RankingConfiguration < ::RankingConfiguration
    def media_noun_plural = "books"

    def supports_year_rollups? = true

    def generated_list_class = ::Books::List

    def generated_lists_high_quality? = false

    def ranking_archive_class = ::Books::RankingArchive

    # A year ranking is unique per year (partial unique index
    # index_ranking_configurations_on_books_year), so this is "the" one.
    def self.year_ranking_for(year) = year_rankings.find_by(year: year)

    # Year rankings that show something: an active list is placed on them and at
    # least one book has a rank. Newest year first.
    scope :public_year_rankings, -> {
      year_rankings
        .where(RankedList.with_active_list.where("ranked_lists.ranking_configuration_id = ranking_configurations.id").arel.exists)
        .where(RankedItem.where("ranked_items.ranking_configuration_id = ranking_configurations.id").where.not(rank: nil).arel.exists)
        .order(year: :desc)
    }

    # Attribute-based (no query): the public gate calls it on every request.
    # Mirrors the year_rankings scope.
    def year_ranking? = global? && !archived? && !primary? && year.present?
  end
end
