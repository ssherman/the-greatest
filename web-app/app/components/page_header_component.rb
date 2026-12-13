# frozen_string_literal: true

# A page's header: the one <h1>, an optional one-line description, and slots
# for a back link above the title, bylines below it, and buttons on the right.
class PageHeaderComponent < ViewComponent::Base
  renders_one :before_title
  renders_one :after_title
  renders_one :actions

  def initialize(title:, description: nil)
    @title = title
    @description = description
  end
end
