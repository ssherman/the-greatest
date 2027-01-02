# frozen_string_literal: true

# How much of the main ranking's top 100, 250, 500 and 1,000 the reader has read: a
# bar and a count per tier, the share of readers they are ahead of, and a
# badge once a tier is fully read. The owner sees zeroed bars and a prompt when
# nothing is read yet; visitors see the card only once something is.
class Books::Profiles::CanonProgressCardComponent < ViewComponent::Base
  def initialize(progress:, audience:)
    @progress = progress
    @audience = audience
  end

  def render?
    !progress.nil? && (owner? || progress.any_read?)
  end

  private

  attr_reader :progress, :audience

  def owner? = audience == :owner

  def tiers = progress.tiers

  def prompt? = owner? && !progress.any_read?
end
