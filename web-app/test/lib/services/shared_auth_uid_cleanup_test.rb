# frozen_string_literal: true

require "test_helper"

module Services
  class SharedAuthUidCleanupTest < ActiveSupport::TestCase
    setup do
      @owner = users(:google_user)
      @stray = users(:password_user)
      [@owner, @stray].each { |u| u.update_columns(auth_uid: "uid-x") }
    end

    def stub_lookup(uid, entries)
      FirebaseAccountLookup.stubs(:call).with(uid, project_id: "p").returns(entries)
    end

    test "dry run reports a fix and writes nothing" do
      stub_lookup("uid-x", [{"providerId" => "google.com", "email" => @owner.email}])

      result = SharedAuthUidCleanup.call(project_id: "p")

      group = result.data[:groups].sole
      assert_equal [:fix, @owner.id, [@stray.id]], [group[:decision], group[:kept_id], group[:cleared_ids]]
      assert_equal "uid-x", @stray.reload.auth_uid
      refute result.data[:applied]
    end

    test "apply clears the stray row and keeps the owner" do
      @stray.update_columns(external_provider_uid: "g-1", display_name: "Owner Name", auth_data: {"a" => 1})
      @stray.sessions.create!(last_active_at: Time.current)
      stub_lookup("uid-x", [{"providerId" => "google.com", "email" => @owner.email, "rawId" => "g-1", "displayName" => "Owner Name"}])

      SharedAuthUidCleanup.call(apply: true, project_id: "p")

      stray = @stray.reload
      assert_equal [nil, nil, nil, {}], [stray.auth_uid, stray.external_provider_uid, stray.display_name, stray.provider_data]
      assert_nil stray.auth_data
      assert_equal 0, stray.sessions.count
      assert_equal "uid-x", @owner.reload.auth_uid
    end

    test "a lookup that matches no row leaves the group alone" do
      stub_lookup("uid-x", [{"providerId" => "google.com", "email" => "nobody@example.com"}])

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      group = result.data[:groups].sole
      assert_equal [:inconclusive, "no owner match"], [group[:decision], group[:reason]]
      assert_equal ["uid-x", "uid-x"], [@owner.reload.auth_uid, @stray.reload.auth_uid]
    end

    test "an address only a password record carries owns nothing" do
      stub_lookup("uid-x", [{"providerId" => "password", "email" => @owner.email}])

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      group = result.data[:groups].sole
      assert_equal [:inconclusive, "no owner match"], [group[:decision], group[:reason]]
      assert_equal ["uid-x", "uid-x"], [@owner.reload.auth_uid, @stray.reload.auth_uid]
    end

    test "trusted entries matching two different rows are inconclusive" do
      stub_lookup("uid-x", [{"providerId" => "google.com", "email" => @owner.email},
        {"providerId" => "apple.com", "email" => @stray.email}])

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      group = result.data[:groups].sole
      assert_equal [:inconclusive, "several owner matches"], [group[:decision], group[:reason]]
      assert_equal ["uid-x", "uid-x"], [@owner.reload.auth_uid, @stray.reload.auth_uid]
    end

    test "a failed lookup is inconclusive and the run continues" do
      a = users(:regular_user)
      b = users(:admin_user)
      [a, b].each { |u| u.update_columns(auth_uid: "uid-y") }
      FirebaseAccountLookup.stubs(:call).with("uid-x", project_id: "p").raises(FirebaseAccountLookup::Error, "boom")
      stub_lookup("uid-y", [{"providerId" => "google.com", "email" => a.email}])

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      by_prefix = result.data[:groups].index_by { |g| g[:decision] }
      assert_equal "lookup failed", by_prefix[:inconclusive][:reason]
      assert_equal [a.id, [b.id]], [by_prefix[:fix][:kept_id], by_prefix[:fix][:cleared_ids]]
      assert_nil b.reload.auth_uid
      assert_equal "uid-x", @stray.reload.auth_uid
    end

    test "a group with a blank-email row is inconclusive" do
      third = users(:regular_user)
      third.update_columns(auth_uid: "uid-x", email: nil)
      FirebaseAccountLookup.expects(:call).never

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      group = result.data[:groups].sole
      assert_equal [:inconclusive, "blank email"], [group[:decision], group[:reason]]
      assert_equal "uid-x", @stray.reload.auth_uid
    end

    test "same-person groups are counted and never touched" do
      @stray.update_columns(email: @owner.email)
      FirebaseAccountLookup.expects(:call).never

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      assert_equal 1, result.data[:same_person_groups]
      assert_empty result.data[:groups]
      assert_equal "uid-x", @stray.reload.auth_uid
    end

    test "a uid shared with a service account is ignored" do
      @stray.update_columns(account_kind: User.account_kinds.fetch("service"))
      FirebaseAccountLookup.expects(:call).never

      result = SharedAuthUidCleanup.call(project_id: "p")

      assert_empty result.data[:groups]
      assert_equal 0, result.data[:same_person_groups]
    end

    test "a token-service failure is inconclusive and the next group still fixes" do
      a = users(:regular_user)
      b = users(:admin_user)
      [a, b].each { |u| u.update_columns(auth_uid: "uid-y") }
      FirebaseAccountLookup.stubs(:call).with("uid-x", project_id: "p").raises(GoogleServiceAccountToken::Error, "no key")
      stub_lookup("uid-y", [{"providerId" => "google.com", "email" => a.email}])

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      by_decision = result.data[:groups].index_by { |g| g[:decision] }
      assert_equal "lookup failed", by_decision[:inconclusive][:reason]
      assert_equal a.id, by_decision[:fix][:kept_id]
    end

    test "yields each group in order as it is decided" do
      a = users(:regular_user)
      b = users(:admin_user)
      [a, b].each { |u| u.update_columns(auth_uid: "uid-y") }
      stub_lookup("uid-x", [{"providerId" => "google.com", "email" => @owner.email}])
      stub_lookup("uid-y", [{"providerId" => "google.com", "email" => a.email}])

      yielded = []
      result = SharedAuthUidCleanup.call(project_id: "p") { |g| yielded << g }

      assert_equal result.data[:groups], yielded
      assert_equal 2, yielded.size
    end

    test "apply revokes the cleared row's api tokens and oauth connections only" do
      stray = users(:regular_user)
      kept = users(:admin_user)
      [stray, kept].each { |u| u.update_columns(auth_uid: "uid-y") }
      stub_lookup("uid-y", [{"providerId" => "google.com", "email" => kept.email}])
      stub_lookup("uid-x", [])
      kept_tokens = kept.api_tokens.count
      stray_tokens = stray.api_tokens.count
      stray_connections = stray.oauth_connections.live.count
      assert_operator stray_tokens, :>, 0
      assert_operator stray_connections, :>, 0

      result = SharedAuthUidCleanup.call(apply: true, project_id: "p")

      group = result.data[:groups].find { |g| g[:decision] == :fix }
      assert_equal [stray_tokens, stray_connections], [group[:revoked_tokens], group[:revoked_connections]]
      assert_equal 0, stray.api_tokens.count
      assert_equal 0, stray.oauth_connections.live.count
      assert_equal kept_tokens, kept.api_tokens.count
      assert_equal kept.oauth_connections.count, kept.oauth_connections.live.count
    end

    test "dry run reports the counts an apply would revoke" do
      stray = users(:regular_user)
      kept = users(:admin_user)
      [stray, kept].each { |u| u.update_columns(auth_uid: "uid-y") }
      stub_lookup("uid-y", [{"providerId" => "google.com", "email" => kept.email}])
      stub_lookup("uid-x", [])

      result = SharedAuthUidCleanup.call(project_id: "p")

      group = result.data[:groups].find { |g| g[:decision] == :fix }
      assert_equal [stray.api_tokens.count, stray.oauth_connections.live.count], [group[:revoked_tokens], group[:revoked_connections]]
      assert_operator group[:revoked_tokens], :>, 0
    end

    test "dry run touches neither tokens nor connections" do
      stray = users(:regular_user)
      kept = users(:admin_user)
      [stray, kept].each { |u| u.update_columns(auth_uid: "uid-y") }
      stub_lookup("uid-y", [{"providerId" => "google.com", "email" => kept.email}])
      stub_lookup("uid-x", [])

      assert_no_difference ["ApiToken.count", "OauthConnection.live.count"] do
        SharedAuthUidCleanup.call(project_id: "p")
      end
    end
  end
end
