module Books
  # Daily sweep: a merge can be undone for 90 days, after which its snapshot goes.
  class PruneMergeSnapshotsJob
    include Sidekiq::Job

    RETENTION = 90.days

    def perform
      MergeSnapshot.where(created_at: ...RETENTION.ago).in_batches.delete_all
    end
  end
end
