# == Schema Information
#
# Table name: users
#
#  id                     :bigint           not null, primary key
#  account_kind           :integer          default("person"), not null
#  auth_data              :jsonb
#  auth_uid               :string
#  confirmation_sent_at   :datetime
#  confirmation_token     :string
#  confirmed_at           :datetime
#  display_name           :string
#  email                  :string
#  email_verified         :boolean          default(FALSE), not null
#  external_provider      :integer
#  external_provider_uid  :string
#  last_sign_in_at        :datetime
#  legacy_migrated        :boolean
#  legacy_v1_data         :text
#  name                   :string
#  original_signup_domain :string
#  photo_url              :string
#  provider_data          :text
#  role                   :integer          default("user"), not null
#  sign_in_count          :integer
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  stripe_customer_id     :string
#
# Indexes
#
#  index_users_on_auth_uid                   (auth_uid)
#  index_users_on_confirmation_token         (confirmation_token) UNIQUE
#  index_users_on_confirmed_at               (confirmed_at)
#  index_users_on_external_provider          (external_provider)
#  index_users_on_external_provider_and_uid  (external_provider,external_provider_uid)
#  index_users_on_lower_email                (lower((email)::text)) UNIQUE
#  index_users_on_stripe_customer_id         (stripe_customer_id)
#
require "test_helper"

class UserTest < ActiveSupport::TestCase
  test "should be valid with valid attributes" do
    assert users(:regular_user).valid?
  end

  test "should require email" do
    user = User.new(display_name: "Test User", name: "Test User Full Name")
    assert_not user.valid?
    assert_includes user.errors[:email], "can't be blank"
  end

  test "should require unique email" do
    user = User.new(email: "user@example.com")
    assert_not user.valid?
    assert_includes user.errors[:email], "has already been taken"
  end

  test "an email differing only in case counts as taken" do
    user = users(:google_user)

    assert_not user.update(email: users(:password_user).email.upcase)
    assert_includes user.errors[:email], "has already been taken"
  end

  test "the database refuses a second row with the same email in any case" do
    assert_raises(ActiveRecord::RecordNotUnique) do
      User.transaction(requires_new: true) do
        users(:google_user).update_column(:email, users(:password_user).email.upcase)
      end
    end
  end

  test "changing an email to one already taken is still refused" do
    user = users(:google_user)

    assert_not user.update(email: users(:password_user).email)
    assert_includes user.errors[:email], "has already been taken"
  end

  test "should default to user role" do
    user = User.new(email: "newuser@example.com", display_name: "New User")
    user.save!
    assert user.user?
  end

  test "should accept valid roles" do
    user = users(:regular_user)
    user.role = :admin
    assert user.valid?
    user.role = :editor
    assert user.valid?
  end

  test "should accept valid external providers" do
    user = users(:regular_user)
    user.external_provider = :facebook
    assert user.valid?
    user.external_provider = :google
    assert user.valid?
  end

  test "should default email_verified to false" do
    user = User.new(email: "newuser@example.com", display_name: "New User")
    user.save!
    assert_not user.email_verified?
  end

  test "should serialize provider_data as JSON" do
    user = users(:regular_user)
    user.provider_data = {"provider_id" => "123", "name" => "John"}
    user.save!
    user.reload
    assert_equal "123", user.provider_data["provider_id"]
    assert_equal "John", user.provider_data["name"]
  end

  test "should have correct role from fixtures" do
    assert users(:admin_user).admin?
    assert users(:regular_user).user?
    assert users(:editor_user).editor?
  end

  # Email confirmation tests
  test "should not be confirmed by default" do
    user = User.new(email: "newuser@example.com", display_name: "New User")
    user.save!
    assert_not user.confirmed?
  end

  test "should generate confirmation token" do
    user = User.new(email: "newuser@example.com", display_name: "New User")
    user.save!

    user.generate_confirmation_token!

    assert user.confirmation_token.present?
    assert user.confirmation_sent_at.present?
    assert_equal 32, Base64.urlsafe_decode64(user.confirmation_token).length
  end

  test "should confirm email" do
    user = User.new(email: "newuser@example.com", display_name: "New User")
    user.save!
    user.generate_confirmation_token!

    user.confirm_email!

    assert user.confirmed?
    assert user.email_verified?
    assert_nil user.confirmation_token
    assert user.confirmed_at.present?
  end

  test "should detect expired confirmation token" do
    user = User.new(email: "newuser@example.com", display_name: "New User")
    user.save!
    user.generate_confirmation_token!

    # Should not be expired immediately
    assert_not user.confirmation_token_expired?

    # Travel to 25 hours later
    travel 25.hours do
      assert user.confirmation_token_expired?
    end
  end

  test "should not expire token if confirmation_sent_at is nil" do
    user = User.new(email: "newuser@example.com", display_name: "New User")
    user.save!

    assert_not user.confirmation_token_expired?
  end

  test "should require unique confirmation token" do
    user1 = User.create!(email: "user1@example.com", display_name: "User 1")
    user2 = User.create!(email: "user2@example.com", display_name: "User 2")

    user1.generate_confirmation_token!
    token = user1.confirmation_token

    # Try to set the same token on user2
    user2.confirmation_token = token
    assert_not user2.valid?
    assert_includes user2.errors[:confirmation_token], "has already been taken"
  end

  # Default user lists

  test "creates 16 default user lists on create" do
    user = User.create!(email: "defaults@example.com", display_name: "Defaults")
    assert_equal 16, user.user_lists.count
  end

  test "creating default lists does not update a new user" do
    user = User.create!(email: "defaults-do-not-touch@example.com", display_name: "Defaults")

    assert_equal user.created_at, user.reload.updated_at
  end

  test "default list counts per subclass" do
    user = User.create!(email: "counts@example.com", display_name: "Counts")
    assert_equal 3, user.user_lists.where(type: "Music::Albums::UserList").count
    assert_equal 1, user.user_lists.where(type: "Music::Songs::UserList").count
    assert_equal 5, user.user_lists.where(type: "Games::UserList").count
    assert_equal 3, user.user_lists.where(type: "Movies::UserList").count
    assert_equal 4, user.user_lists.where(type: "Books::UserList").count
  end

  test "default list names follow subclass convention" do
    user = User.create!(email: "names@example.com", display_name: "Names")
    name = user.user_lists.where(type: "Music::Albums::UserList", list_type: 0).first.name
    assert_equal "Favorite Albums", name
  end

  test "default_user_list_for looks up a default list" do
    user = User.create!(email: "lookup@example.com", display_name: "Lookup")
    list = user.default_user_list_for(Games::UserList, :favorites)
    assert_not_nil list
    assert_instance_of Games::UserList, list
    assert list.favorites?
  end

  test "destroying user destroys user_lists" do
    user = User.create!(email: "bye@example.com", display_name: "Bye")
    assert_difference "UserList.count", -16 do
      user.destroy
    end
  end

  test "destroying a user destroys their books reading goals" do
    user = User.create!(
      email: "reading-goal-delete@example.com", role: :user, email_verified: true
    )
    goal = Books::ReadingGoal.create!(
      user: user, name: "Delete me", target_count: 1,
      starts_on: Date.new(2026, 1, 1), ends_on: Date.new(2026, 12, 31)
    )

    user.destroy!

    refute Books::ReadingGoal.exists?(goal.id)
  end

  test "has the legacy-migration columns" do
    assert_includes User.column_names, "external_provider_uid"
    assert_includes User.column_names, "legacy_migrated"
    assert_includes User.column_names, "legacy_v1_data"
  end

  test "member? is true for a user with an active stripe membership" do
    assert users(:regular_user).member?
  end

  test "member? is true for a comped user" do
    assert users(:editor_user).member?
  end

  test "member? is false for a user whose comp has expired" do
    refute users(:user_with_expired_comp).member?
  end

  test "member? is false for a user with no membership at all" do
    user = users(:admin_user)
    user.memberships.destroy_all

    refute user.member?
  end

  test "granting_membership returns the row that grants access, not merely the newest" do
    user = users(:regular_user)
    user.memberships.create!(
      source: :stripe, status: :incomplete_expired,
      stripe_subscription_id: "sub_abandoned_attempt", stripe_customer_id: "cus_regular"
    )

    assert_equal memberships(:regular_user_monthly), user.granting_membership
  end

  # Every foreign key into users needs a matching has_many carrying a dependent:
  # option. Without one, Postgres rejects the DELETE and
  # Admin::UsersController#destroy raises ActiveRecord::InvalidForeignKey --
  # a 500 on a button an admin can press. corrections and donations were in
  # exactly that state on main; contact_messages would have been the sixth.
  #
  # These assert on the ROWS, not on the association names, so they still hold
  # if an association is renamed.

  test "destroying a user keeps their contact messages and clears the sender" do
    user = users(:regular_user)
    message = contact_messages(:books_pending)

    user.destroy!

    assert_nil message.reload.user_id
    assert_equal "user@example.com", message.email,
      "the snapshotted address is what makes the message answerable after the account is gone"
  end

  test "destroying a user keeps the corrections they submitted" do
    user = users(:regular_user)
    correction = corrections(:war_and_peace_pending)

    user.destroy!

    assert_nil correction.reload.user_id
  end

  test "destroying a user keeps the corrections they resolved" do
    user = users(:admin_user)
    correction = corrections(:crime_resolved)

    user.destroy!

    assert_nil correction.reload.resolved_by_id
    assert_predicate correction, :persisted?
  end

  test "destroying a user keeps the lists they claimed and clears the claimer" do
    user = users(:regular_user)
    list = ::Books::List.create!(name: "Claimed", status: :unapproved)
    list.update_columns(claimed_by_id: user.id)

    user.destroy!

    assert_nil list.reload.claimed_by_id
    assert_predicate list, :persisted?
  end

  test "destroying a user keeps the match decisions they claimed" do
    user = users(:admin_user)
    decision = MatchDecision.create!(finder: "X", outcome: :matched, confidence: :high, decided_by: :ai, claimed_by: user)

    user.destroy!

    assert_nil decision.reload.claimed_by_id
    assert_predicate decision, :persisted?
  end

  test "destroying a user keeps the duplicate pairs they claimed" do
    user = users(:admin_user)
    pair = DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: 1, item_b_id: 2, source: :ai, claimed_by: user)

    user.destroy!

    assert_nil pair.reload.claimed_by_id
    assert_predicate pair, :persisted?
  end

  test "destroying a user keeps the corrections they claimed" do
    user = users(:admin_user)
    correction = corrections(:war_and_peace_pending)
    correction.update_columns(claimed_by_id: user.id)

    user.destroy!

    assert_nil correction.reload.claimed_by_id
    assert_predicate correction, :persisted?
  end

  test "destroying a user keeps their donations" do
    user = users(:regular_user)
    donation = donations(:regular_user_gift)

    user.destroy!

    assert_nil donation.reload.user_id
  end

  test "destroying a user keeps the memberships they granted" do
    user = users(:admin_user)
    membership = memberships(:editor_user_comped)

    user.destroy!

    assert_nil membership.reload.granted_by_id
    assert_predicate membership, :persisted?
  end

  # Shane's call, 2026-08-30: news_posts.user_id is NOT NULL and belongs_to is
  # required, so nullify would only trade InvalidForeignKey for
  # NotNullViolation. Destroying the posts means deleting an author removes
  # their published articles from the site -- accepted deliberately over
  # blocking the deletion.
  test "destroying a user destroys the news posts they authored" do
    user = users(:admin_user)
    post_ids = NewsPost.where(user_id: user.id).pluck(:id)
    assert_not_empty post_ids, "fixture guard: admin_user must author posts for this to mean anything"

    user.destroy!

    assert_empty NewsPost.where(id: post_ids)
  end

  # 20,063 rows in production already have a nil email -- they migrated via
  # upsert_all, which bypasses validations, so the model and the table have
  # been disagreeing. X supplies no email for roughly 4% of sign-ins, and
  # refusing those outright is worse than an account that cannot be linked.
  test "an OAuth account may have no email" do
    user = User.new(
      auth_uid: "x-uid-no-email",
      external_provider: :twitter,
      email_verified: false,
      role: :user
    )

    assert user.valid?, user.errors.full_messages.join(", ")
  end

  test "two OAuth accounts may both have no email" do
    User.create!(
      auth_uid: "x-uid-no-email-1",
      external_provider: :twitter,
      email_verified: false,
      role: :user
    )

    second = User.new(
      auth_uid: "x-uid-no-email-2",
      external_provider: :twitter,
      email_verified: false,
      role: :user
    )

    # Rails' uniqueness validator compares `email IS NULL`, so without
    # allow_nil the second nil-email row collides with the first even though
    # Postgres permits any number of NULLs.
    assert second.valid?, second.errors.full_messages.join(", ")
  end

  test "a password account still requires an email" do
    user = User.new(
      auth_uid: "password-uid-no-email",
      external_provider: :password,
      email_verified: false,
      role: :user
    )

    refute user.valid?
    assert_includes user.errors[:email], "can't be blank"
  end

  test "an account with no provider at all still requires an email" do
    user = User.new(auth_uid: "orphan-uid", email_verified: false, role: :user)

    refute user.valid?
    assert_includes user.errors[:email], "can't be blank"
  end

  test "email uniqueness is still enforced when an email is present" do
    duplicate = User.new(
      email: users(:google_user).email,
      auth_uid: "some-other-uid",
      external_provider: :google,
      email_verified: true,
      role: :user
    )

    refute duplicate.valid?
    assert_includes duplicate.errors[:email], "has already been taken"
  end

  # --- service accounts -------------------------------------------------------

  test "account_kind defaults to person" do
    assert users(:regular_user).person?
    refute users(:regular_user).service?
    assert users(:agent_runner_service_account).service?
  end

  test "person and service scopes partition users" do
    assert_includes User.person, users(:regular_user)
    refute_includes User.person, users(:agent_runner_service_account)
    assert_includes User.service, users(:agent_runner_service_account)
  end

  test "service_account_email builds an address on the .invalid domain" do
    assert_equal "agent-runner@service-accounts.thegreatest.invalid", User.service_account_email("agent-runner")
    assert_match User::SERVICE_ACCOUNT_NAME_FORMAT, "agent-runner"
    refute_match User::SERVICE_ACCOUNT_NAME_FORMAT, "Agent Runner"
    refute_match User::SERVICE_ACCOUNT_NAME_FORMAT, "agent_runner"
  end

  test "creating a person creates the default user lists" do
    user = User.create!(email: "person-lists@example.com", role: :user, email_verified: false, display_name: "P")

    assert_operator user.user_lists.count, :>, 0
  end

  test "creating a service account creates no user lists" do
    user = User.create!(
      email: User.service_account_email("lists-check"), role: :user, email_verified: false,
      display_name: "lists-check", account_kind: :service
    )

    assert_equal 0, user.user_lists.count
  end
end
