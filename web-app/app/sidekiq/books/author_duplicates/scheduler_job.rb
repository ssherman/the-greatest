# frozen_string_literal: true

# Runs every five minutes. Tops the author_duplicates queue up with the authors whose duplicate check
# is due, best first, once the queue has drained below low water. It never looks at how many pairs are
# waiting for an agent: the queue is meant to fill. Does nothing unless the setting is on, or while the
# failure brake is on (many checks failing).
class Books::AuthorDuplicates::SchedulerJob
  include Sidekiq::Job

  def perform
    settings = Rails.configuration.x.author_duplicates
    return unless settings.enabled
    return if Services::Books::AuthorDuplicates::FailureBrake.on?
    return if Sidekiq::Queue.new("author_duplicates").size >= settings.low_water

    queued_at = Time.current.to_f
    Services::Books::AuthorDuplicates::DueAuthors.ids(limit: settings.batch_size).each do |author_id|
      Books::AuthorDuplicates::CheckAuthorJob.perform_async(author_id, queued_at)
    end
  end
end
