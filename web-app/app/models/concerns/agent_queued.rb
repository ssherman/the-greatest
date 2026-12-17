# What a row needs to sit in an agent work queue (Services::WorkQueue): who
# holds it, and whether it waits for a person. The including model defines the
# scope `queue_open` and the method `queue_open?`: the rows an agent could
# still act on, and whether this one is such a row.
module AgentQueued
  extend ActiveSupport::Concern

  included do
    belongs_to :claimed_by, class_name: "User", optional: true

    # Open rows the agents gave up on or skipped.
    scope :needing_a_person, -> { queue_open.where.not(needs_human_at: nil) }
  end

  # An agent holds it: open, under a lease that has not run out.
  def held? = queue_open? && lease_expires_at.present? && lease_expires_at > Time.current

  # Agents gave up on it or skipped it, and it still waits for a person.
  def needs_person? = queue_open? && needs_human_at.present?
end
