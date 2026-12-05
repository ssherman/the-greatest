# One-off repair, queued by `books:titles:clear_duplicate_subtitles APPLY=1`:
# clears every subtitle the book's title already ends with. The write runs here
# so a long pass never ties up a terminal.
class Books::ClearDuplicateSubtitlesJob
  include Sidekiq::Job

  def perform
    result = Services::Books::Titles::ClearDuplicateSubtitles.call(dry_run: false)
    logger.info("ClearDuplicateSubtitles cleared #{result.data[:changed]} books, " \
      "skipped #{result.data[:skipped_protected]} protected")
  end
end
