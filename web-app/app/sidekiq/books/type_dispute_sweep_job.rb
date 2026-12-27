# frozen_string_literal: true

# Sends books labelled both Fiction and Nonfiction, or whose label the judge
# contradicted, to the categories research queue. Safe to run again.
class Books::TypeDisputeSweepJob
  include Sidekiq::Job

  sidekiq_options queue: :low, retry: 1

  def perform
    opened = Services::Books::Categories::TypeDispute.sweep
    Rails.logger.info("event=book_type_dispute_sweep opened=#{opened}")
  end
end
