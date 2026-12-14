# frozen_string_literal: true

require "test_helper"
require "rake"

class FirebaseSharedUidsRakeTest < ActiveSupport::TestCase
  setup do
    unless Rake::Task.task_defined?("firebase:clear_foreign_auth_uids")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/firebase_migration.rake").to_s }
    end
    @task = Rake::Task["firebase:clear_foreign_auth_uids"]
    @task.reenable
    @result = Services::SharedAuthUidCleanup::Result.new(
      success?: true,
      errors: [],
      data: {applied: false, same_person_groups: 2, groups: [
        {uid_prefix: "abcd12", row_ids: [1, 2], kept_id: 1, cleared_ids: [2], decision: :fix, reason: nil,
         revoked_tokens: 3, revoked_connections: 1}
      ]}
    )
  end

  test "prints a dry run line without any address" do
    Services::SharedAuthUidCleanup.expects(:call).with(apply: false).multiple_yields([@result.data[:groups].first]).returns(@result)

    out, = capture_io { @task.invoke }

    assert_match(/DRY RUN/, out)
    assert_match(/abcd12/, out)
    assert_match(/would_revoke_tokens=3 would_revoke_connections=1/, out)
    assert_match(/cleared=\[?2\]?/, out)
    refute_includes out, "@"
  end

  test "APPLY=1 applies and reports revoked counts" do
    Services::SharedAuthUidCleanup.expects(:call).with(apply: true).multiple_yields([@result.data[:groups].first]).returns(@result)
    ENV["APPLY"] = "1"

    out, = capture_io { @task.invoke }

    assert_match(/revoked_tokens=3 revoked_connections=1/, out)
    refute_match(/would_revoke/, out)
  ensure
    ENV.delete("APPLY")
  end
end
