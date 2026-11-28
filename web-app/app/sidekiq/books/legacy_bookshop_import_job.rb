# frozen_string_literal: true

# Runs the legacy Bookshop.org EAN import for real (about 77k rows) on the low
# queue, so the rake task does not hold the work. Counts land in the worker log.
class Books::LegacyBookshopImportJob
  include Sidekiq::Job

  sidekiq_options queue: :low

  def perform
    result = Services::Books::BuyLinks::LegacyBookshopImport.call(dry_run: false)

    if result.success?
      Rails.logger.info("Legacy Bookshop.org import applied: #{result.data.map { |k, v| "#{k}=#{v}" }.join(", ")}")
    else
      Rails.logger.error("Legacy Bookshop.org import failed: #{result.errors.join("; ")}")
    end
  end
end
