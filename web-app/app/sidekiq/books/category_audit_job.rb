# frozen_string_literal: true

# Tops the categories queue up with ranked books whose labels nobody has checked.
# Safe to run again.
class Books::CategoryAuditJob
  include Sidekiq::Job

  sidekiq_options queue: :low, retry: 1

  def perform(waiting = Services::Books::Categories::QueueAudit::WAITING)
    data = Services::Books::Categories::QueueAudit.call(waiting: waiting).data
    Rails.logger.info("event=book_category_audit queued=#{data[:queued]} remaining=#{data[:remaining]}")
  end
end
