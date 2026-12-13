# frozen_string_literal: true

# The outermost element of a page. The layout's <main> already supplies the
# container and page padding, so this adds neither: it only picks the shape.
#
#   :wide   - full layout width, for pages that are mainly a grid or table of items
#   :narrow - one centered 768px column, for forms and prose-led pages
#
# Extra options (id:, data:, aria:, class:) land on the wrapper, so a page can
# keep a Stimulus controller on its outermost element. See docs/guides/style-guide.md.
class PageComponent < ViewComponent::Base
  SHAPE_CLASSES = {
    wide: "space-y-8",
    narrow: "mx-auto max-w-3xl space-y-8"
  }.freeze

  def initialize(shape:, **html_options)
    raise ArgumentError, "unknown page shape #{shape.inspect}; use :wide or :narrow" unless SHAPE_CLASSES.key?(shape)

    @shape = shape
    @html_options = html_options
  end

  def call
    extra = @html_options[:class]
    tag.div(content, **@html_options, class: [SHAPE_CLASSES.fetch(@shape), extra].compact.join(" "))
  end
end
