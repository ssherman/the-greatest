require "test_helper"

class Admin::UsersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:admin_user)
    @editor = users(:editor_user)
    @regular_user = users(:regular_user)

    host! Rails.application.config.domains[:music]
    sign_in_as(@admin, stub_auth: true)
  end

  test "should get index" do
    get admin_users_url
    assert_response :success
  end

  test "should get index with search query" do
    get admin_users_url(q: "admin")
    assert_response :success
  end

  test "should filter users by email on search" do
    get admin_users_url(q: "admin@example.com")
    assert_response :success
  end

  test "should handle empty search results without error" do
    get admin_users_url(q: "nonexistentemail@nowhere.com")
    assert_response :success
  end

  test "a percent sign in the search is a literal, not a wildcard" do
    get admin_users_url(q: "%")
    assert_response :success
    assert_equal [], @controller.view_assigns["users"].map(&:id)
  end

  test "a partial search still matches a user by email substring" do
    get admin_users_url(q: "admin@")
    assert_response :success
    assert_includes @controller.view_assigns["users"].map(&:id), users(:admin_user).id
  end

  test "an array search parameter does not error" do
    get admin_users_url(q: ["admin"])
    assert_response :success
  end

  test "should get show" do
    get admin_user_url(@regular_user)
    assert_response :success
  end

  test "should get edit" do
    get edit_admin_user_url(@regular_user)
    assert_response :success
  end

  test "should update user with valid data" do
    patch admin_user_url(@regular_user), params: {
      user: {
        display_name: "Updated Display Name"
      }
    }
    assert_redirected_to admin_user_url(@regular_user)
    @regular_user.reload
    assert_equal "Updated Display Name", @regular_user.display_name
  end

  test "should update user role" do
    patch admin_user_url(@regular_user), params: {
      user: {
        role: "editor"
      }
    }
    assert_redirected_to admin_user_url(@regular_user)
    @regular_user.reload
    assert_equal "editor", @regular_user.role
  end

  test "should not update user with invalid data" do
    patch admin_user_url(@regular_user), params: {
      user: {
        email: ""
      }
    }
    assert_response :unprocessable_entity
  end

  test "should not update user with duplicate email" do
    patch admin_user_url(@regular_user), params: {
      user: {
        email: @admin.email
      }
    }
    assert_response :unprocessable_entity
  end

  test "should destroy user" do
    user_to_delete = User.create!(
      email: "todelete@example.com",
      role: :user,
      email_verified: false
    )

    assert_difference("User.count", -1) do
      delete admin_user_url(user_to_delete)
    end
    assert_redirected_to admin_users_url
  end

  test "should destroy a user who submitted, reviewed and claimed a book submission" do
    user = User.create!(email: "submission-person@example.com", role: :user, email_verified: false)
    submission = Books::BookSubmission.create!(
      user: user, reviewed_by: user, claimed_by: user, input_method: :goodreads, goodreads_book_id: 5107
    )

    assert_difference("User.count", -1) do
      delete admin_user_url(user)
    end
    assert_redirected_to admin_users_url
    submission.reload
    assert_equal [nil, nil, nil], [submission.user_id, submission.reviewed_by_id, submission.claimed_by_id]
  end

  test "should destroy a user who claimed a match decision" do
    user = User.create!(email: "decision-claimer@example.com", role: :user, email_verified: false)
    decision = MatchDecision.create!(finder: "X", outcome: :matched, confidence: :high, decided_by: :ai, claimed_by: user)

    assert_difference("User.count", -1) do
      delete admin_user_url(user)
    end
    assert_redirected_to admin_users_url
    assert_nil decision.reload.claimed_by_id
  end

  test "should destroy a user who claimed a duplicate pair" do
    user = User.create!(email: "pair-claimer@example.com", role: :user, email_verified: false)
    pair = DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: 1, item_b_id: 2, source: :ai, claimed_by: user)

    assert_difference("User.count", -1) do
      delete admin_user_url(user)
    end
    assert_redirected_to admin_users_url
    assert_nil pair.reload.claimed_by_id
  end

  test "destroy purges cached public reading goals belonging to the user" do
    user_to_delete = User.create!(
      email: "reading-goal-owner-to-delete@example.com",
      role: :user,
      email_verified: false
    )
    goal = Books::ReadingGoal.create!(
      user: user_to_delete,
      name: "Deleted owner's public goal",
      target_count: 12,
      starts_on: Date.new(2026, 1, 1),
      ends_on: Date.new(2026, 12, 31),
      public: true
    )
    expected_urls = ["https://#{Rails.application.config.domains[:books]}/reading_goals/#{goal.id}"]
    ::Books::ReadingGoals::PurgeCachedPagesJob.clear

    Sidekiq::Testing.fake! do
      delete admin_user_url(user_to_delete)

      assert_equal [["books", expected_urls]],
        ::Books::ReadingGoals::PurgeCachedPagesJob.jobs.map { |job| job.fetch("args") }
    end
  end

  test "destroy does not enqueue a goal purge before its transaction commits" do
    user_to_delete = User.create!(
      email: "rollback-reading-goal-owner@example.com",
      role: :user,
      email_verified: false
    )
    Books::ReadingGoal.create!(
      user: user_to_delete,
      name: "Rollback deleted owner's public goal",
      target_count: 12,
      starts_on: Date.new(2026, 1, 1),
      ends_on: Date.new(2026, 12, 31),
      public: true
    )
    ::Books::ReadingGoals::PurgeCachedPagesJob.clear

    Sidekiq::Testing.fake! do
      User.transaction(requires_new: true) do
        delete admin_user_url(user_to_delete)

        assert_empty ::Books::ReadingGoals::PurgeCachedPagesJob.jobs
        raise ActiveRecord::Rollback
      end

      assert_empty ::Books::ReadingGoals::PurgeCachedPagesJob.jobs
      assert User.exists?(user_to_delete.id)
    end
  end

  test "should destroy user with submitted external links" do
    user_to_delete = User.create!(
      email: "linksubmitter@example.com",
      role: :user,
      email_verified: false
    )

    # Create an external link submitted by this user
    external_link = ExternalLink.create!(
      name: "Test Link",
      url: "https://example.com",
      parent: music_artists(:the_beatles),
      submitted_by_id: user_to_delete.id
    )

    assert_difference("User.count", -1) do
      delete admin_user_url(user_to_delete)
    end
    assert_redirected_to admin_users_url

    # Verify the external link still exists but submitted_by_id is nullified
    external_link.reload
    assert_nil external_link.submitted_by_id
  end

  # The admin delete button raised ActiveRecord::InvalidForeignKey for any user
  # who had submitted a correction, made a donation, resolved a correction,
  # granted a membership, written a news post, or (once this branch landed) sent
  # a contact message. Every one of those foreign keys is exercised here, on one
  # user, so the button is proven rather than each association in isolation --
  # the model tests cover them one at a time.
  test "should destroy user who touched every table that references users" do
    user_to_delete = User.create!(email: "everything@example.com", role: :admin, email_verified: false)

    message = ContactMessage.create!(user: user_to_delete, email: "everything@example.com",
      message: "A question about the rankings.", domain: :books)
    submitted = corrections(:dark_side_pending)
    submitted.update!(user: user_to_delete)
    resolved = corrections(:crime_resolved)
    resolved.update!(resolved_by: user_to_delete)
    donation = Donation.create!(user: user_to_delete, amount_cents: 500, status: :succeeded, domain: :books)
    granted = memberships(:editor_user_comped)
    granted.update!(granted_by: user_to_delete)
    post = NewsPost.create!(user: user_to_delete, title: "Hello", body: "Body", domain: :books)

    assert_difference("User.count", -1) do
      delete admin_user_url(user_to_delete)
    end
    assert_redirected_to admin_users_url

    # Kept, minus the person: these rows outlive the account.
    assert_nil message.reload.user_id
    assert_nil submitted.reload.user_id
    assert_nil resolved.reload.resolved_by_id
    assert_nil donation.reload.user_id
    assert_nil granted.reload.granted_by_id

    # Deleted with the account: news_posts.user_id is NOT NULL, so the post
    # cannot outlive its author.
    assert_empty NewsPost.where(id: post.id)
  end

  test "should destroy user with an oauth connection" do
    user_to_delete = User.create!(email: "oauthowner@example.com", role: :user, email_verified: false)
    connection = OauthConnection.create!(
      user: user_to_delete, application: oauth_applications(:claude_code),
      resource: "mcp", scopes: ["books:read"], approved_at: Time.current
    )
    issue_oauth_token(connection)
    OauthAccessGrant.create!(
      application: oauth_applications(:claude_code), resource_owner_id: user_to_delete.id,
      connection_id: connection.id, token: "grant-secret", expires_in: 600,
      redirect_uri: "http://localhost/callback"
    )

    assert_difference("User.count", -1) do
      delete admin_user_url(user_to_delete)
    end
    assert_redirected_to admin_users_url
    assert_not OauthConnection.exists?(connection.id)
    assert_empty OauthAccessToken.where(connection_id: connection.id)
    assert_empty OauthAccessGrant.where(connection_id: connection.id)
  end

  test "should destroy user with a saved search" do
    user_to_delete = User.create!(
      email: "searchowner@example.com",
      role: :user,
      email_verified: false
    )

    saved_search = Books::SavedSearch.create!(user: user_to_delete, criteria: {"genre_match_mode" => "any"})

    assert_difference("User.count", -1) do
      delete admin_user_url(user_to_delete)
    end
    assert_redirected_to admin_users_url

    # Verify the saved search was destroyed along with the user (dependent: :destroy)
    # rather than raising ActiveRecord::InvalidForeignKey.
    assert_nil SavedSearch.find_by(id: saved_search.id)
  end

  test "should destroy user with a goodreads import" do
    user_to_delete = User.create!(email: "goodreadsowner@example.com", role: :user, email_verified: false)
    import = Books::GoodreadsImport.create!(user: user_to_delete, status: :complete)

    assert_difference("User.count", -1) do
      delete admin_user_url(user_to_delete)
    end
    assert_redirected_to admin_users_url
    assert_not Books::GoodreadsImport.exists?(import.id)
  end

  test "should allow admin access" do
    get admin_users_url
    assert_response :success
  end

  test "should deny editor access" do
    sign_in_as(@editor, stub_auth: true)
    get admin_users_url
    assert_redirected_to music_root_url
  end

  test "should deny regular user access" do
    sign_in_as(@regular_user, stub_auth: true)
    get admin_users_url
    assert_redirected_to music_root_url
  end

  test "should deny unauthenticated access" do
    # Reset session to simulate unauthenticated user
    reset!
    host! Rails.application.config.domains[:music]
    get admin_users_url
    assert_redirected_to music_root_url
  end

  test "renders the games layout when browsing from the games host" do
    host! Rails.application.config.domains[:games]
    sign_in_as(@admin, stub_auth: true)

    get admin_users_path

    assert_response :success
    assert_select "aside[data-testid=admin-sidebar]"
    assert_select "title", text: /The Greatest Games/
    assert_match %r{/assets/games-[^"]*\.css}, response.body
    assert_no_match %r{/assets/music-[^"]*\.css}, response.body
  end

  test "renders the music layout when browsing from the music host" do
    host! Rails.application.config.domains[:music]
    sign_in_as(@admin, stub_auth: true)

    get admin_users_path

    assert_response :success
    assert_select "aside[data-testid=admin-sidebar]"
    assert_select "title", text: /The Greatest Music/
    assert_match %r{/assets/music-[^"]*\.css}, response.body
    assert_no_match %r{/assets/games-[^"]*\.css}, response.body
  end

  test "show renders for a user with reviews" do
    assert_operator @regular_user.reviews.count, :>, 0
    get admin_user_url(@regular_user)
    assert_response :success
  end

  test "show prints a fractional rating as entered" do
    Review.create!(user: @regular_user, reviewable: books_books(:got), rating: "3.75", body: "<p>Close.</p>")
    get admin_user_url(@regular_user)

    assert_select "td.tabular-nums", text: "3.75"
  end

  test "show prints a whole-star rating without a trailing zero" do
    Review.create!(user: @regular_user, reviewable: books_books(:got), rating: 2, body: "<p>Meh.</p>")
    get admin_user_url(@regular_user)

    assert_select "td.tabular-nums", text: "2"
    assert_select "td.tabular-nums", text: "2.0", count: 0
  end

  test "show renders for a user with an unrated review" do
    Review.create!(user: @regular_user, reviewable: books_books(:got), body: "<p>No stars.</p>")
    get admin_user_url(@regular_user)
    assert_response :success
  end

  test "show renders for a user with no reviews" do
    user = users(:editor_user)
    user.reviews.destroy_all
    get admin_user_url(user)
    assert_response :success
  end

  # The setup block puts this request on the MUSIC host, which is exactly the
  # case a path-only link breaks in: /admin/reviews routes on the books host
  # only. Asserts on the generated URL, not on markup -- this is a routing
  # decision, not presentation, and it is invisible in development where every
  # host resolves to localhost.
  test "review links on the user page carry the books host" do
    get admin_user_url(@regular_user)
    assert_response :success
    assert_includes response.body, Rails.application.config.domains[:books]
  end

  # Not a fixed query count -- that would break every time an unrelated panel is
  # added to this page. Instead: adding four more reviews must not add any
  # queries. Drop includes(:reviewable) from the controller and this fails by
  # exactly four.
  test "the reviews card does not issue a query per review" do
    baseline = sql_query_count { get admin_user_url(@regular_user) }

    [:combo_steinbeck, :got, :clash, :of_mice_and_men].each do |slug|
      @regular_user.reviews.create!(reviewable: books_books(slug), rating: 3)
    end

    grown = sql_query_count { get admin_user_url(@regular_user) }

    assert_equal baseline, grown,
      "the reviews card N+1s: 4 extra reviews cost #{grown - baseline} extra queries"
  end

  private

  def sql_query_count
    count = 0
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_, _, _, _, payload|
      count += 1 unless payload[:name].in?(["SCHEMA", "TRANSACTION"])
    end
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end
