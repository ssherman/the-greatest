# frozen_string_literal: true

# The white surface every piece of page content sits on. On books the page
# background is base-200 (cream), so base-100 panels read as white cards.
#
# padded: false drops the card body so a table can run edge to edge inside an
# overflow wrapper; a title needs the body, so the two can't be combined.
class PanelComponent < ViewComponent::Base
  # The white surface on its own, for a block that brings its own padding and
  # layout (a grid column, a centered call to action). PANEL_CLASSES adds
  # daisyUI's card, which is a flex column that stretches its children.
  SURFACE_CLASSES = "rounded-box bg-base-100 border border-base-300 shadow-sm"
  PANEL_CLASSES = "card bg-base-100 border border-base-300 shadow-sm"

  def initialize(title: nil, title_id: nil, padded: true, tag: :section, **html_options)
    raise ArgumentError, "an unpadded panel cannot have a title" if title && !padded

    @title = title
    @title_id = title_id
    @padded = padded
    @tag = tag
    @html_options = html_options
  end

  def call
    extra = @html_options[:class]
    content_tag(@tag, **@html_options, class: [PANEL_CLASSES, extra].compact.join(" ")) do
      if @padded
        tag.div(class: "card-body") { safe_join([heading, content].compact) }
      else
        tag.div(content, class: "overflow-x-auto")
      end
    end
  end

  private

  def heading
    tag.h2(@title, id: @title_id, class: "card-title min-w-0 [overflow-wrap:anywhere]") if @title
  end
end
