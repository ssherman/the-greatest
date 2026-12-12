# frozen_string_literal: true

# Destroys book and edition images that fail the cover size rules. Run once,
# from books:covers:remove_junk[apply]; the counts go to the worker log.
class Books::Covers::RemoveJunkJob
  include Sidekiq::Job

  sidekiq_options queue: :low

  def perform(limit = nil, only_reason = nil)
    result = Services::Books::Covers::RemoveJunk.call(apply: true, limit: limit, only_reason: only_reason)
    Rails.logger.info("Books cover junk removal: destroyed=#{result.data[:destroyed]} only_reason=#{only_reason.inspect} by_parent_type=#{result.data[:by_parent_type]} by_size=#{result.data[:by_size]} unknown_dimensions=#{result.data[:unknown_dimensions]}")
  end
end
