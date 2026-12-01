# What the enrichment queue page and the fact check Changes page share: the
# per-status counts behind the status tabs and how a user is named in a row.
module Admin::QueuePageHelpers
  extend ActiveSupport::Concern

  included do
    helper_method :user_name
  end

  private

  def status_counts(type)
    grouped = ::EnrichmentRequest.for_kind(type.kind).group(:status).count
    ::EnrichmentRequest.statuses.keys.index_with { |status| grouped.fetch(status, 0) }
  end

  def user_name(user)
    return unless user

    user.display_name.presence || user.name.presence || user.email
  end
end
