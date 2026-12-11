# frozen_string_literal: true

# One AdSense unit spanning the full width of a book grid, after the 60th card.
# AFTER_INDEX = 59 lands on a row boundary at every width of the grid (2/3/4/5/6
# columns all divide 60), so the unit never splits a row of cards.
#
# The markup is the same for every visitor (pages are shared and cacheable), so
# the row ships hidden and books--ad-slot reveals it only once the visitor is
# allowed ads. Members never see it.
class Books::AdRowComponent < ViewComponent::Base
  AFTER_INDEX = 59

  def initialize(index:)
    @index = index
  end

  def render?
    index == AFTER_INDEX && grid_slot.present? && helpers.books_ads_page?
  end

  private

  attr_reader :index

  def client
    Rails.application.config.x.books_ads.client
  end

  def grid_slot
    Rails.application.config.x.books_ads.grid_slot
  end
end
