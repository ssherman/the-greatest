# frozen_string_literal: true

# One row of the book page's "Appears on" card. Its own component so the
# visible rows and the ones behind <details> share one definition.
class Books::ListAppearanceRowComponent < ViewComponent::Base
  def initialize(listing:, item_count:)
    @listing = listing
    @item_count = item_count
  end

  private

  def list
    @listing.list
  end

  # The position is the published one but the count covers catalog books only,
  # so P can exceed C (a list may even store its year as the position).
  def show_count?
    @item_count.present? && @listing.position <= @item_count
  end

  def weight
    @listing.weight
  end

  # Same shape as Lists::CardComponent#source_line.
  def meta_line
    year = list.yearly_award? ? "Yearly Award" : list.year_published
    [list.source.presence, year.presence].compact.join(" · ")
  end
end
