require "test_helper"

module Services
  module Api
    class AppSessionsTest < ActiveSupport::TestCase
      setup do
        @user = users(:regular_user)
      end

      test "create stores only a digest and returns the secret once" do
        made = AppSessions.create(user: @user, client: "ios", ip: "203.0.113.9", user_agent: "TGB/1.0")
        assert_match AppSessions::SECRET_FORMAT, made[:secret]
        assert_equal Digest::SHA256.hexdigest(made[:secret]), made[:session].token_digest
        assert made[:session].ios?
        assert_equal @user, made[:session].user
        assert_equal ["203.0.113.9", "TGB/1.0"], [made[:session].ip_address, made[:session].user_agent]
        assert_not_includes made[:session].reload.attributes.values, made[:secret]
      end

      test "authenticate finds a live session and refuses the rest without raising" do
        made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
        assert_equal made[:session], AppSessions.authenticate(made[:secret])
        [nil, "", "tga_short", "tga_#{"x" * 40}", "tg_#{"m" * 40}", "tga_\xFF", made[:secret].encode("UTF-16LE")].each do |bad|
          assert_nil AppSessions.authenticate(bad), bad.inspect
        end
      end

      test "a malformed secret never reaches the database" do
        assert_no_queries { AppSessions.authenticate("tga_nope") }
      end

      test "an idle or over-age session does not authenticate" do
        made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
        made[:session].update_columns(last_active_at: 91.days.ago)
        assert_nil AppSessions.authenticate(made[:secret])

        made[:session].update_columns(last_active_at: Time.current, created_at: 366.days.ago)
        assert_nil AppSessions.authenticate(made[:secret])
      end

      test "record_use writes at most once a day" do
        made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
        assert_no_changes -> { made[:session].reload.last_active_at } do
          AppSessions.record_use(made[:session])
        end
        made[:session].update_columns(last_active_at: 2.days.ago)
        AppSessions.record_use(made[:session])
        assert_in_delta Time.current, made[:session].reload.last_active_at, 5
      end

      test "revoke destroys the row and is silent for a dead or malformed secret" do
        made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
        assert_difference -> { Session.count }, -1 do
          AppSessions.revoke(made[:secret])
        end
        assert_nothing_raised do
          AppSessions.revoke(made[:secret])
          AppSessions.revoke("junk")
        end
      end

      test "revoke answers the session it ended, expired or not, and nil when there was none" do
        made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
        made[:session].update_columns(last_active_at: 91.days.ago)

        assert_equal made[:session], AppSessions.revoke(made[:secret])
        assert_nil AppSessions.revoke(made[:secret])
      end

      test "destroying a user's sessions ends their app session" do
        made = AppSessions.create(user: @user, client: "ios", ip: nil, user_agent: nil)
        @user.sessions.destroy_all
        assert_nil AppSessions.authenticate(made[:secret])
      end

      test "shape? recognises an app token by its prefix alone" do
        assert AppSessions.shape?("tga_anything")
        [nil, "", "tg_#{"m" * 40}", "tgg_abc", "tga_x".encode("UTF-16LE")].each do |other|
          assert_not AppSessions.shape?(other), other.inspect
        end
      end
    end
  end
end
