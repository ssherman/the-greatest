# frozen_string_literal: true

# The Rankings card on the admin list page: which global ranking configurations
# the list is on, whether it counts there, and a way to take it off one.
#
# Member-owned rankings are only counted, never listed: they can number in the
# hundreds, and removing a list from one would change a member's own ranking
# without telling them.
class Admin::Lists::RankingsComponent < ViewComponent::Base
  FRAME_ID = "list_ranked_lists"

  attr_reader :list

  def initialize(list:)
    @list = list
  end

  # Main ranking first, then year rankings newest first, then the rest by name.
  def global_placements
    @global_placements ||= list.ranked_lists
      .joins(:ranking_configuration)
      .where(ranking_configurations: {global: true})
      .includes(:ranking_configuration)
      .sort_by do |placement|
        configuration = placement.ranking_configuration
        [
          main?(configuration) ? 0 : 1,
          configuration.year.present? ? 0 : 1,
          -configuration.year.to_i,
          configuration.name.to_s.downcase
        ]
      end
  end

  def member_rankings_count
    @member_rankings_count ||= list.ranked_lists
      .joins(:ranking_configuration)
      .where(ranking_configurations: {global: false})
      .count
  end

  # Rankings only count active lists (ItemRankings::Calculator).
  def not_counted?
    !list.active?
  end

  def kind_label(ranking_configuration)
    if main?(ranking_configuration)
      "Main"
    elsif ranking_configuration.archived?
      "Archived"
    elsif ranking_configuration.year.present?
      ranking_configuration.year.to_s
    else
      "Global"
    end
  end

  def ranking_path(ranking_configuration)
    Admin::DomainRouting.ranking_configuration_config(ranking_configuration)&.dig(:path)
  end

  private

  # default_primary? queries on every call; the main ranking is looked up once
  # per configuration class instead.
  def main?(ranking_configuration)
    @main_ids ||= {}
    klass = ranking_configuration.class
    @main_ids[klass] = klass.default_primary&.id unless @main_ids.key?(klass)
    @main_ids[klass] == ranking_configuration.id
  end
end
