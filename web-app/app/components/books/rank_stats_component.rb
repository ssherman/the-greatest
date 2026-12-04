# frozen_string_literal: true

# Rank / Score / Lists row under the book title. Every box carries a third
# line (stat-desc): a box without one drops its number below its neighbours.
class Books::RankStatsComponent < ViewComponent::Base
  def initialize(ranked_item:, ranked_count:, list_count:)
    @ranked_item = ranked_item
    @ranked_count = ranked_count
    @list_count = list_count
  end

  def render?
    @ranked_item.present?
  end

  private

  def score
    helpers.number_with_precision(@ranked_item.score, precision: 2, delimiter: ",")
  end

  def ranked_count
    helpers.number_with_delimiter(@ranked_count)
  end
end
