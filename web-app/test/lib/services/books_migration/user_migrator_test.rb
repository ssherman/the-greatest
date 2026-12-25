require "test_helper"

class Services::BooksMigration::UserMigratorTest < ActiveSupport::TestCase
  def run_migrator(rows)
    m = Services::BooksMigration::UserMigrator.new
    m.stubs(:legacy_each).multiple_yields(*rows.zip)
    m.call
  end

  # A fully-populated legacy users row (String keys, as record.attributes yields).
  def legacy_attrs(overrides = {})
    {
      "id" => 90001, "email" => "u90001@example.com", "name" => "Nine", "display_name" => "Niner",
      "photo_url" => "http://img/9.png", "auth_uid" => "fb-9", "auth_data" => {"uid" => "fb-9"},
      "provider_data" => "{\"2\":{\"providerId\":\"google.com\"}}", "email_verified" => true,
      "external_provider" => 2, "role" => 0, "sign_in_count" => 3,
      "last_sign_in_at" => Time.utc(2020, 1, 1), "stripe_customer_id" => nil,
      "external_provider_uid" => "100005840193753", "migrated" => true,
      "old_user_data" => "{\"id\":\"90001\",\"provider\":\"facebook\"}",
      "created_at" => Time.utc(2015, 4, 28, 5, 28, 51), "updated_at" => Time.utc(2016, 1, 1)
    }.merge(overrides)
  end

  test "maps a legacy user to the new columns, preserving id and enums" do
    result = run_migrator([legacy_attrs])
    assert result[:success], result[:error]
    assert_equal 1, result[:data][:count]
    u = User.find(90001)
    assert_equal "u90001@example.com", u.email
    assert_equal "Niner", u.display_name
    assert_equal "100005840193753", u.external_provider_uid
    assert_equal true, u.legacy_migrated
    assert_equal "{\"id\":\"90001\",\"provider\":\"facebook\"}", u.legacy_v1_data
    assert_equal "google", u.external_provider  # raw int 2 -> :google
    assert_equal "user", u.role                 # raw int 0 -> :user
    assert_equal({"uid" => "fb-9"}, u.auth_data)
  end

  test "keeps a null email (presence validation bypassed)" do
    result = run_migrator([legacy_attrs("id" => 90002, "email" => nil)])
    assert result[:success], result[:error]
    assert_nil User.find(90002).email
  end

  test "a second account with a taken email fails the run" do
    # Its own savepoint: the refused insert aborts the transaction it runs in.
    result = nil
    User.transaction(requires_new: true) do
      result = run_migrator([
        legacy_attrs("id" => 90003, "email" => "dup@example.com"),
        legacy_attrs("id" => 90004, "email" => "Dup@example.com")
      ])
      raise ActiveRecord::Rollback
    end

    assert_not result[:success]
    assert_match "index_users_on_lower_email", result[:error]
  end

  test "does not fire create_default_user_lists" do
    assert_no_difference -> { UserList.count } do
      run_migrator([legacy_attrs("id" => 90005)])
    end
  end

  test "preserves a nil external_provider" do
    run_migrator([legacy_attrs("id" => 90006, "external_provider" => nil)])
    assert_nil User.find(90006).external_provider
  end

  test "preserves legacy created_at and updated_at" do
    ca = Time.utc(2014, 7, 1, 2, 27, 33)
    ua = Time.utc(2019, 3, 15, 12, 0, 0)
    run_migrator([legacy_attrs("id" => 90007, "created_at" => ca, "updated_at" => ua)])
    u = User.find(90007)
    assert_equal ca, u.created_at
    assert_equal ua, u.updated_at
  end

  test "carries the migrated flag false and the v1 blob" do
    run_migrator([legacy_attrs("id" => 90008, "migrated" => false, "old_user_data" => "{\"x\":1}")])
    u = User.find(90008)
    assert_equal false, u.legacy_migrated
    assert_equal "{\"x\":1}", u.legacy_v1_data
  end

  test "is idempotent on id" do
    rows = [legacy_attrs("id" => 90009)]
    run_migrator(rows)
    assert_no_difference -> { User.count } do
      run_migrator(rows)
    end
  end

  test "provider_data JSON string round-trips through the serialize coder" do
    run_migrator([legacy_attrs("id" => 90010, "provider_data" => "{\"2\":{\"providerId\":\"google.com\"}}")])
    assert_equal({"2" => {"providerId" => "google.com"}}, User.find(90010).provider_data)
  end

  test "provider_data with a repeated key migrates, the last value winning" do
    raw = "{\"4\":{\"providerId\":\"password\",\"uid\":\"a\"},\"4\":{\"providerId\":\"password\",\"uid\":\"b\"}}"
    result = run_migrator([legacy_attrs("id" => 90012, "provider_data" => raw)])
    assert result[:success], result[:error]
    assert_equal({"4" => {"providerId" => "password", "uid" => "b"}}, User.find(90012).provider_data)
  end

  test "malformed provider_data still fails the run" do
    result = run_migrator([legacy_attrs("id" => 90013, "provider_data" => "{not json")])
    assert_not result[:success]
    assert_match "90013", result[:error]
  end

  test "stores a blank provider_data as nil without crashing" do
    result = run_migrator([legacy_attrs("id" => 90011, "provider_data" => "")])
    assert result[:success], result[:error]
    assert_nil User.find(90011).provider_data
  end

  # --- A row that already exists here: accounts are maintained here ---

  NEWER = Time.utc(2017, 1, 1)

  def profile(user)
    [user.name, user.display_name, user.photo_url, user.sign_in_count, user.last_sign_in_at,
      user.legacy_v1_data, user.legacy_migrated]
  end

  test "a second run keeps the sign-in fields of a user who already exists" do
    run_migrator([legacy_attrs])
    run_migrator([legacy_attrs("auth_uid" => "other-uid", "email" => "other@example.com",
      "email_verified" => false, "external_provider_uid" => "999", "auth_data" => {"uid" => "other-uid"},
      "provider_data" => "{\"1\":{\"providerId\":\"twitter.com\"}}", "external_provider" => 1,
      "updated_at" => NEWER)])
    u = User.find(90001)
    assert_equal ["fb-9", "u90001@example.com", true, "100005840193753", {"uid" => "fb-9"},
      {"2" => {"providerId" => "google.com"}}, "google"],
      [u.auth_uid, u.email, u.email_verified, u.external_provider_uid, u.auth_data, u.provider_data, u.external_provider]
  end

  test "a second run does not make an existing row findable by legacy's new uid" do
    run_migrator([legacy_attrs])
    run_migrator([legacy_attrs("auth_uid" => "other-uid", "role" => 1, "updated_at" => NEWER)])
    assert_nil User.person.find_by(auth_uid: "other-uid")
  end

  test "a second run keeps the role of a user who already exists" do
    run_migrator([legacy_attrs])
    run_migrator([legacy_attrs("role" => 1, "updated_at" => NEWER)])
    assert_equal "user", User.find(90001).role
  end

  test "a role change made here survives the next run" do
    run_migrator([legacy_attrs])
    User.find(90001).update_columns(role: User.roles[:editor])
    run_migrator([legacy_attrs("updated_at" => NEWER)])
    assert_equal "editor", User.find(90001).role
  end

  test "a new legacy user is inserted with the user role" do
    run_migrator([legacy_attrs("id" => 90020, "role" => 1)])
    assert_equal "user", User.find(90020).role
  end

  test "a legacy row at or above the reserved id fails the run and leaves the account here alone" do
    native = User.create!(id: 150_123, email: "here@example.com", auth_uid: "here-uid", role: :admin)
    result = run_migrator([
      legacy_attrs("id" => 90021),
      legacy_attrs("id" => 150_123, "email" => "legacy@example.com", "auth_uid" => "legacy-uid")
    ])
    assert_not result[:success]
    assert_match "150123", result[:error]
    native.reload
    assert_equal ["here@example.com", "here-uid", "admin"], [native.email, native.auth_uid, native.role]
  end

  test "a legacy row below the ceiling leaves an account created here alone" do
    native = User.create!(id: 150_124, email: "here2@example.com", auth_uid: "here-uid-2", role: :admin)
    result = run_migrator([legacy_attrs("id" => 90022, "email" => "legacy2@example.com", "auth_uid" => "legacy-uid-2")])
    assert result[:success], result[:error]
    native.reload
    assert_equal ["here2@example.com", "here-uid-2", "admin"], [native.email, native.auth_uid, native.role]
  end

  test "a V1 uid written here survives the next run" do
    run_migrator([legacy_attrs("auth_uid" => nil)])
    User.find(90001).update_columns(auth_uid: "tgbv1-90001")
    run_migrator([legacy_attrs("auth_uid" => nil, "updated_at" => NEWER)])
    assert_equal "tgbv1-90001", User.find(90001).auth_uid
  end

  # --- auth_uid on an existing row is never taken from legacy ---

  def email_less(overrides = {})
    legacy_attrs({"email" => nil, "auth_uid" => nil}.merge(overrides))
  end

  test "never fills a blank uid from legacy, even on an account with no email" do
    run_migrator([email_less])
    run_migrator([email_less("auth_uid" => "late-uid", "updated_at" => NEWER)])
    assert_nil User.find(90001).auth_uid
  end

  test "never fills a uid here that is only whitespace" do
    run_migrator([email_less])
    User.find(90001).update_columns(email: "  ", auth_uid: "")
    run_migrator([email_less("auth_uid" => "late-uid", "email" => " ")])
    assert_equal "", User.find(90001).auth_uid
  end

  test "never replaces a uid that is already set here" do
    run_migrator([email_less("auth_uid" => "first-uid")])
    run_migrator([email_less("auth_uid" => "late-uid")])
    assert_equal "first-uid", User.find(90001).auth_uid
  end

  # --- stripe_customer_id ---

  test "fills a blank stripe customer id" do
    run_migrator([legacy_attrs])
    run_migrator([legacy_attrs("stripe_customer_id" => "cus_1")])
    assert_equal "cus_1", User.find(90001).stripe_customer_id
  end

  test "never replaces a stripe customer id" do
    run_migrator([legacy_attrs("stripe_customer_id" => "cus_1")])
    run_migrator([legacy_attrs("stripe_customer_id" => "cus_2")])
    assert_equal "cus_1", User.find(90001).stripe_customer_id
  end

  # --- Profile fields follow whichever side changed last ---

  def changed_profile(overrides = {})
    legacy_attrs({
      "name" => "Ten", "display_name" => "Tenner", "photo_url" => "http://img/10.png", "sign_in_count" => 9,
      "last_sign_in_at" => Time.utc(2016, 6, 1), "old_user_data" => "{\"v\":2}", "migrated" => false
    }.merge(overrides))
  end

  test "takes profile fields from legacy when legacy is newer" do
    run_migrator([legacy_attrs])
    run_migrator([changed_profile("updated_at" => NEWER, "created_at" => Time.utc(2010, 1, 1))])
    u = User.find(90001)
    assert_equal ["Ten", "Tenner", "http://img/10.png", 9, Time.utc(2016, 6, 1), "{\"v\":2}", false], profile(u)
    assert_equal [NEWER, Time.utc(2015, 4, 28, 5, 28, 51)], [u.updated_at, u.created_at]
  end

  test "keeps profile fields when the row here is newer" do
    run_migrator([legacy_attrs])
    here = Time.utc(2018, 1, 1)
    User.find(90001).update_columns(display_name: "Here", updated_at: here)
    run_migrator([changed_profile("updated_at" => NEWER)])
    u = User.find(90001)
    assert_equal ["Nine", "Here", "http://img/9.png", 3, Time.utc(2020, 1, 1), "{\"id\":\"90001\",\"provider\":\"facebook\"}", true], profile(u)
    assert_equal here, u.updated_at
  end

  test "keeps profile fields when both sides have the same updated_at" do
    run_migrator([legacy_attrs])
    run_migrator([changed_profile])
    assert_equal ["Nine", "Niner", "http://img/9.png", 3, Time.utc(2020, 1, 1), "{\"id\":\"90001\",\"provider\":\"facebook\"}", true],
      profile(User.find(90001))
  end

  test "one run inserts a new user and updates an existing one by their own rules" do
    run_migrator([legacy_attrs])
    run_migrator([
      legacy_attrs("role" => 1, "updated_at" => NEWER, "display_name" => "New"),
      legacy_attrs("id" => 90030, "email" => "u90030@example.com", "role" => 2)
    ])
    assert_equal ["user", "New"], User.find(90001).then { |u| [u.role, u.display_name] }
    assert_equal "user", User.find(90030).role
  end

  test "a new legacy row whose uid another account holds is inserted with a blank uid" do
    users(:google_user).update_columns(auth_uid: "fb-held")
    result = run_migrator([legacy_attrs("id" => 90101, "auth_uid" => "fb-held")])
    assert_nil User.find(90101).auth_uid
    assert_equal 1, result[:data][:blanked_auth_uids]
  end

  test "two new legacy rows sharing a uid in one batch are both inserted blank" do
    result = run_migrator([legacy_attrs("id" => 90102, "auth_uid" => "fb-twin"), legacy_attrs("id" => 90103, "email" => "u90103@example.com", "auth_uid" => "fb-twin")])
    assert_equal [nil, nil], [User.find(90102).auth_uid, User.find(90103).auth_uid]
    assert_equal 2, result[:data][:blanked_auth_uids]
  end

  test "a new legacy row with an unshared uid keeps it" do
    result = run_migrator([legacy_attrs("id" => 90104, "auth_uid" => "fb-own")])
    assert_equal "fb-own", User.find(90104).auth_uid
    assert_equal 0, result[:data][:blanked_auth_uids]
  end

  test "an existing row that shares a uid is not counted on later runs" do
    users(:google_user).update_columns(auth_uid: "fb-held")
    run_migrator([legacy_attrs("id" => 90105, "auth_uid" => "fb-held")])
    result = run_migrator([legacy_attrs("id" => 90105, "auth_uid" => "fb-held")])
    assert_equal 0, result[:data][:blanked_auth_uids]
  end

  test "blank legacy uids are never treated as shared" do
    result = run_migrator([legacy_attrs("id" => 90106, "auth_uid" => ""), legacy_attrs("id" => 90107, "email" => "u90107@example.com", "auth_uid" => nil)])
    assert_equal [0, ""], [result[:data][:blanked_auth_uids], User.find(90106).auth_uid]
  end

  test "uids that differ only in case are not shared" do
    users(:google_user).update_columns(auth_uid: "fb-Case")
    run_migrator([legacy_attrs("id" => 90108, "auth_uid" => "fb-case")])
    assert_equal "fb-case", User.find(90108).auth_uid
  end
end
