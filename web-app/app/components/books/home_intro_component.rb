# frozen_string_literal: true

# The books homepage intro, in two parts because they sit on either side of
# the h1 the view renders on every page: :banner above it, :intro below it.
#
# The news link is pinned to the launch post on purpose. It must not follow
# newer posts; it stays until someone changes it here by hand.
#
# The list count goes through RankedList.with_active_list, the same count the
# /rankings page shows as "Lists we count", so the two pages always agree.
class Books::HomeIntroComponent < ViewComponent::Base
  PARTS = %i[banner intro].freeze
  NEWS_POST_SLUG = "the-new-greatest-books-is-here"

  def initialize(ranking_configuration:, part:)
    raise ArgumentError, "part must be one of #{PARTS.inspect}, got #{part.inspect}" unless PARTS.include?(part)

    @ranking_configuration = ranking_configuration
    @part = part
  end

  def lists_count
    @lists_count ||= ranking_configuration.ranked_lists.with_active_list.count
  end

  private

  attr_reader :ranking_configuration, :part
end
