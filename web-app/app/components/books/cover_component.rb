# frozen_string_literal: true

# The cover on the book page sidebar. A cover under 200px wide would look
# broken stretched across the sidebar, so it shows at its own width, centred in
# the same grey 2:3 box the placeholder uses. Covers with no recorded width
# render full, as before.
class Books::CoverComponent < ViewComponent::Base
  def initialize(book:)
    @book = book
  end

  def image
    @book.primary_image
  end

  def width
    Services::Books::Covers::Rules.width_of(image)
  end

  def display_mode
    return :placeholder unless image&.file&.attached?
    return :framed if width && width < Services::Books::Covers::Rules::UPGRADE_BELOW

    :full
  end
end
