require "test_helper"

class Books::ClearDuplicateSubtitlesJobTest < ActiveSupport::TestCase
  test "clears the duplicated subtitles for real" do
    result = Services::Books::Titles::ClearDuplicateSubtitles::Result.new(success?: true, errors: [],
      data: {changes: [], changed: 0, skipped_protected: 0})
    Services::Books::Titles::ClearDuplicateSubtitles.expects(:call).with(dry_run: false).returns(result)

    Books::ClearDuplicateSubtitlesJob.new.perform
  end
end
