# frozen_string_literal: true

# The book page's "Year-end lists" card: the lists on the public year rankings
# the book is on, grouped by year (newest first), each group headed by a link to
# the year's page. Like ListAppearancesComponent, the first VISIBLE rows always
# show and the rest sit in a native <details> (no JavaScript: the page is edge-cached).
class Books::YearListAppearancesComponent < ViewComponent::Base
  VISIBLE = 25

  def initialize(listings:, item_counts:)
    @listings = listings
    @item_counts = item_counts
  end

  def render?
    @listings.any?
  end

  private

  # [[groups, collapsed]]: the visible rows, then (past VISIBLE) the rest.
  def sections
    rest = @listings.drop(VISIBLE)
    result = [[@listings.first(VISIBLE).group_by(&:year), false]]
    result << [rest.group_by(&:year), true] if rest.any?
    result
  end

  def total_for(year)
    totals[year]
  end

  def totals
    @totals ||= @listings.group_by(&:year).transform_values(&:size)
  end

  def item_count(listing)
    @item_counts[listing.list_id]
  end
end
