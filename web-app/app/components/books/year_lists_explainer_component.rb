# frozen_string_literal: true

# Explains what a year-end list is and how it feeds the main ranking. Shown at
# the top of the year pages (:short), and in full on /rankings (:full).
class Books::YearListsExplainerComponent < ViewComponent::Base
  VARIANTS = %i[full short].freeze
  EXAMPLE_YEAR = 2024

  def initialize(variant:, year_ranking: nil)
    raise ArgumentError, "unknown variant #{variant.inspect}; use :full or :short" unless VARIANTS.include?(variant)

    @variant = variant
    @year_ranking = year_ranking
  end

  private

  attr_reader :variant, :year_ranking

  def full? = variant == :full

  def year = year_ranking&.year || EXAMPLE_YEAR

  def title = "The Best Books of #{year}"

  # The year's own page when we know the year; otherwise the index of them.
  def title_path
    year_ranking ? helpers.books_year_ranking_path(year: year_ranking.year) : helpers.books_year_rankings_path
  end
end
