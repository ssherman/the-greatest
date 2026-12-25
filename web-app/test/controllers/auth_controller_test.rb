require "test_helper"

class AuthControllerTest < ActionDispatch::IntegrationTest
  def setup
    Rails.application.config.x.rate_limit_store.clear
    Services::JwtValidationService.reset_cert_cache!
    FirebaseTokenHelper.stub_certs
    stub_account_lookup_empty
    Session.delete_all
  end

  # AuthenticationService now builds a real ProviderEmailResolver on every
  # sign-in, which -- on an auth_uid miss -- reaches Identity Toolkit. None
  # of the tests below exercise that lookup, so the default here makes the
  # provider-record lookup find nothing, which makes the resolver fall back
  # to the token's own `email` claim -- and AuthenticationService offers that
  # claim only when email_verified is exactly true, which
  # FirebaseTokenHelper's default token is. A test of an UNVERIFIED claim
  # must stub the provider record it means
  # (FirebaseAccountLookup.stubs(:call)), as production would supply one.
  def stub_account_lookup_empty
    Services::GoogleServiceAccountToken.stubs(:access_token).returns("test-service-account-token")
    WebMock.stub_request(:post, %r{\Ahttps://identitytoolkit\.googleapis\.com/v1/projects/[^/]+/accounts:lookup\z})
      .to_return(
        status: 200,
        body: {users: []}.to_json,
        headers: {"Content-Type" => "application/json"}
      )
  end

  test "signs in with a valid token and returns the user" do
    token = FirebaseTokenHelper.token({
      "sub" => "uid-ctrl-1",
      "email" => "ctrl.one@example.com",
      "firebase" => {"sign_in_provider" => "password"}
    })

    post auth_sign_in_path, params: {jwt: token}, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    assert body["success"]
    assert_equal "ctrl.one@example.com", body["user"]["email"]
    assert_equal "password", body["user"]["provider"]
  end

  test "an unexpected failure is a plain 500 to the visitor, and is reported" do
    Services::AuthenticationService.stubs(:call).raises(RuntimeError, "boom")
    ErrorTracking.expects(:report).with(instance_of(RuntimeError)).once

    post auth_sign_in_path, params: {jwt: "test_token"}, as: :json

    assert_response :internal_server_error
    assert_equal({"success" => false, "error" => "Authentication failed"}, response.parsed_body)
  end

  test "rejects a missing jwt" do
    post auth_sign_in_path, params: {}, as: :json

    assert_response :unauthorized
    refute JSON.parse(response.body)["success"]
  end

  # F2 end to end: the payload that used to grant takeover must now be inert.
  test "a client-supplied user_data email cannot claim another user's account" do
    victim = users(:google_user)
    token = FirebaseTokenHelper.token({
      "sub" => "attacker-uid",
      "email" => "attacker@example.com",
      "firebase" => {"sign_in_provider" => "password"}
    })

    post auth_sign_in_path, params: {
      jwt: token,
      provider: "password",
      user_data: {"providerData" => [{"providerId" => "password", "email" => victim.email}]}
    }, as: :json

    assert_response :success
    victim.reload
    assert_equal "firebase-google-uid-456", victim.auth_uid
    refute_equal victim.id, JSON.parse(response.body)["user"]["id"]
  end

  test "rejects a token minted for another Firebase project" do
    post auth_sign_in_path, params: {jwt: FirebaseTokenHelper.token({"aud" => "other-project"})}, as: :json

    assert_response :unauthorized
    assert_equal "Invalid authentication token", JSON.parse(response.body)["error"]
  end

  test "rejects an alg=none token" do
    post auth_sign_in_path, params: {jwt: FirebaseTokenHelper.token({}, alg: "none")}, as: :json

    assert_response :unauthorized
    assert_equal "invalid_token", JSON.parse(response.body)["error_code"]
  end

  test "returns email_verification_required when an unverified email hits an existing account" do
    Services::FirebaseAccountLookup.stubs(:call).returns([
      {"providerId" => "password", "email" => users(:google_user).email}
    ])
    token = FirebaseTokenHelper.token({
      "sub" => "attacker-uid-2",
      "email" => users(:google_user).email,
      "email_verified" => false,
      "firebase" => {"sign_in_provider" => "password"}
    })

    post auth_sign_in_path, params: {jwt: token}, as: :json

    assert_response :unauthorized
    assert_equal "email_verification_required", JSON.parse(response.body)["error_code"]
  end

  # F3. Comparing the raw session cookie (as the sign-out test below does)
  # doesn't work here: sign_in unconditionally writes to `session`, so a
  # freshly (re-)encrypted cookie goes out whether or not reset_session ran --
  # and this app has no page that establishes a session before authentication
  # (public pages are edge-cached and deliberately carry no per-visitor
  # session state), so there's no real pre-auth cookie to capture as "before"
  # either way. What reset_session actually changes is the session id
  # CookieStore embeds *inside* the encrypted payload: an ordinary write
  # preserves whatever id was already there, and only reset_session (via
  # Rack's delete_session) replaces it. So this establishes a real prior
  # session with one sign-in, then confirms a second sign-in rotates that
  # embedded id rather than just re-encrypting the same one.
  test "rotates the session id on sign in" do
    post auth_sign_in_path, params: {
      jwt: FirebaseTokenHelper.token({"sub" => "uid-fix-1a", "email" => "fix.one.a@example.com"})
    }, as: :json
    before = request.session.id.public_id

    post auth_sign_in_path, params: {
      jwt: FirebaseTokenHelper.token({"sub" => "uid-fix-1", "email" => "fix.one@example.com"})
    }, as: :json

    assert_response :success
    refute_equal before, request.session.id.public_id, "session id must rotate to prevent fixation"
  end

  # Comparing raw cookie bytes would stay green even with fixation reopened:
  # any write to `session` re-emits a freshly encrypted cookie. CookieStore's
  # internal session id is only replaced by reset_session, so compare that.
  test "rotates the session id on sign out" do
    post auth_sign_in_path, params: {
      jwt: FirebaseTokenHelper.token({"sub" => "uid-fix-2", "email" => "fix.two@example.com"})
    }, as: :json
    before = request.session.id.public_id

    post auth_sign_out_path, as: :json

    assert_response :success
    refute_equal before, request.session.id.public_id, "session id must rotate to prevent fixation"
  end

  test "records the request host as the signup domain for a new user" do
    post auth_sign_in_path,
      params: {jwt: FirebaseTokenHelper.token({"sub" => "uid-host-1", "email" => "host.one@example.com"})},
      headers: {"HOST" => "dev.thegreatest.games"},
      as: :json

    assert_response :success
    assert_equal "dev.thegreatest.games", User.find_by(auth_uid: "uid-host-1").original_signup_domain
  end

  # check_provider's asymmetry -- disclose an OAuth provider, never disclose
  # that a password account exists -- IS the security control (avoids email
  # enumeration of password accounts). These tests restore coverage the Task 6
  # brief's full-file replacement silently dropped.
  test "check_provider returns the neutral body for a blank email" do
    post auth_check_provider_path, params: {email: ""}, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    refute body["has_oauth_provider"]
    assert_nil body["provider"]
    assert_nil body["message"]
  end

  test "check_provider discloses the provider for an OAuth account" do
    post auth_check_provider_path, params: {email: users(:google_user).email}, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    assert body["has_oauth_provider"]
    assert_equal "google", body["provider"]
  end

  test "check_provider discloses nothing for a password account" do
    post auth_check_provider_path, params: {email: users(:password_user).email}, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    refute body["has_oauth_provider"]
    assert_nil body["provider"]
    assert_nil body["message"]
  end

  test "check_provider is indistinguishable between a password account and no account at all" do
    post auth_check_provider_path, params: {email: users(:password_user).email}, as: :json
    password_body = JSON.parse(response.body)

    post auth_check_provider_path, params: {email: "no-such-account@example.com"}, as: :json
    no_account_body = JSON.parse(response.body)

    assert_response :success
    assert_equal password_body, no_account_body
  end

  test "check_provider looks up the email case-insensitively" do
    post auth_check_provider_path, params: {email: users(:google_user).email.upcase}, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    assert body["has_oauth_provider"]
    assert_equal "google", body["provider"]
  end

  # The database holds case-insensitively duplicate email rows -- 33 groups /
  # 69 rows in the production snapshot, still being minted by a signup race
  # (median gap within a group: 0.2s) and by UserMigrator's upsert_all, which
  # bypasses the uniqueness validation by design. UserAuthenticationService
  # already resolves the ambiguity with .order(:id).first; check_provider must
  # describe the same row, or it advertises a provider the sign-in path will
  # not actually use.
  test "check_provider describes the same row sign-in would bind to" do
    email = "duplicate-order@example.com"
    now = Time.current
    # Explicit ids inserted HIGH first, so the two fresh tuples usually land in
    # the heap in reverse id order and an unordered scan reaches the high-id row
    # first. Usually, not always: Postgres does not promise where a tuple goes,
    # so there is deliberately no "scan reaches the high id first" precondition
    # -- one like it in AuthorBooksQueryTest failed CI with nothing wrong in the
    # code. An unlucky run passes without exercising the ordering; it never
    # fails falsely. (Rewriting a row to relocate it is worse: under the
    # parallel suite Postgres does a HOT update in place and the row never
    # moves.) Ids are far above the sequence so they cannot collide, and the
    # test transaction rolls them back.
    high_id = 2_000_000_001
    low_id = 2_000_000_000
    User.insert_all(
      [
        {id: high_id, email: email, role: 0, email_verified: false,
         external_provider: User.external_providers[:google], created_at: now, updated_at: now},
        {id: low_id, email: email, role: 0, email_verified: false,
         external_provider: User.external_providers[:password], created_at: now, updated_at: now}
      ]
    )

    post auth_check_provider_path, params: {email: email}, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    refute body["has_oauth_provider"],
      "check_provider must describe the lowest-id row (password), not whichever row the scan reached first"
    assert_nil body["provider"]
  end

  test "throttles repeated sign-in attempts from one visitor" do
    bad = FirebaseTokenHelper.token({"aud" => "other-project"})

    (AuthController::SIGN_IN_RATE + 1).times do
      post auth_sign_in_path, params: {jwt: bad}, as: :json
    end

    assert_response :too_many_requests
    refute JSON.parse(response.body)["success"]
  end

  test "throttles repeated provider checks from one visitor" do
    (AuthController::CHECK_PROVIDER_RATE + 1).times do
      post auth_check_provider_path, params: {email: "someone@example.com"}, as: :json
    end

    assert_response :too_many_requests
  end

  # A loop from a single integration-test session proves the limit trips, but
  # not that it is keyed correctly -- every request in this process comes from
  # 127.0.0.1 unless REMOTE_ADDR says otherwise, so a test like the two above
  # would pass identically against `by: -> { "constant" }`. Only two DIFFERENT
  # visitor ips can tell visitor_ip and a shared bucket apart: with by:
  # visitor_ip each gets its own bucket and the second visitor is unaffected;
  # with a shared key the second visitor's request would land in the first's
  # already-exhausted bucket.
  test "check_provider rate limit is keyed per visitor, not shared" do
    (AuthController::CHECK_PROVIDER_RATE + 1).times do
      post auth_check_provider_path, params: {email: "someone@example.com"},
        env: {"REMOTE_ADDR" => "203.0.113.5"}, as: :json
    end
    assert_response :too_many_requests

    post auth_check_provider_path, params: {email: "someone@example.com"},
      env: {"REMOTE_ADDR" => "203.0.113.9"}, as: :json

    assert_response :success
  end

  test "sign_in rate limit is keyed per visitor, not shared" do
    bad = FirebaseTokenHelper.token({"aud" => "other-project"})

    (AuthController::SIGN_IN_RATE + 1).times do
      post auth_sign_in_path, params: {jwt: bad}, env: {"REMOTE_ADDR" => "203.0.113.5"}, as: :json
    end
    assert_response :too_many_requests

    post auth_sign_in_path, params: {jwt: bad}, env: {"REMOTE_ADDR" => "203.0.113.9"}, as: :json

    assert_response :unauthorized
  end

  # The M1 audit finding: when visitor_ip trusted CF-Connecting-IP, a client
  # talking to the origin could send a new value with every request and never
  # fill a bucket. The header must now make no difference.
  test "rotating CF-Connecting-IP does not buy a fresh check_provider bucket" do
    AuthController::CHECK_PROVIDER_RATE.times do |i|
      post auth_check_provider_path, params: {email: "someone@example.com"},
        headers: {"CF-Connecting-IP" => "198.51.100.#{i + 1}"},
        env: {"REMOTE_ADDR" => "203.0.113.5"}, as: :json
    end

    post auth_check_provider_path, params: {email: "someone@example.com"},
      headers: {"CF-Connecting-IP" => "198.51.100.250"},
      env: {"REMOTE_ADDR" => "203.0.113.5"}, as: :json

    assert_response :too_many_requests
  end

  test "check_provider names every registry provider, not only the enabled ones" do
    apple_user = User.create!(
      email: "apple.person@example.com",
      auth_uid: "apple-uid-check-provider",
      external_provider: :apple,
      email_verified: true,
      role: :user
    )

    post auth_check_provider_path, params: {email: apple_user.email}, as: :json

    body = JSON.parse(response.body)
    assert body["has_oauth_provider"],
      "Apple ships disabled but 1,521 Apple users exist and still need the hint"
    assert_equal "apple", body["provider"]
  end

  test "check_provider still refuses to advertise password accounts" do
    post auth_check_provider_path, params: {email: users(:password_user).email}, as: :json

    body = JSON.parse(response.body)
    refute body["has_oauth_provider"], "advertising password accounts is an enumeration oracle"
    assert_nil body["provider"]
  end

  test "check_provider advertises X by its registry label" do
    x_user = User.create!(
      email: "x.person@example.com",
      auth_uid: "x-uid-check-provider",
      external_provider: :twitter,
      email_verified: false,
      role: :user
    )

    post auth_check_provider_path, params: {email: x_user.email}, as: :json

    body = JSON.parse(response.body)
    assert body["has_oauth_provider"]
    assert_equal "twitter", body["provider"]
    assert_includes body["message"], "X",
      "the message must use the registry label, not a capitalised enum name"
  end

  # L3: these three actions skip the CSRF token (edge-cached pages cannot carry
  # one), so JSON is what keeps a cross-site HTML form out: a form can send
  # urlencoded, multipart or text/plain without a CORS preflight, never JSON.
  test "sign_in refuses a form-encoded body and signs nobody in" do
    post auth_sign_in_path, params: {jwt: FirebaseTokenHelper.token({"sub" => "uid-l3-form", "email" => "l3.form@example.com"})}

    assert_response :unsupported_media_type
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal 0, Session.count
    assert_nil cookies[:tg_session]
  end

  test "sign_in refuses a text/plain body" do
    post auth_sign_in_path,
      params: {jwt: FirebaseTokenHelper.token({"sub" => "uid-l3-text", "email" => "l3.text@example.com"})}.to_json,
      headers: {"CONTENT_TYPE" => "text/plain"}

    assert_response :unsupported_media_type
    assert_equal 0, Session.count
    assert_nil cookies[:tg_session]
  end

  test "sign_in accepts JSON with a charset parameter" do
    post auth_sign_in_path,
      params: {jwt: FirebaseTokenHelper.token({"sub" => "uid-l3-charset", "email" => "l3.charset@example.com"})}.to_json,
      headers: {"CONTENT_TYPE" => "application/json; charset=utf-8"}

    assert_response :success
    assert_equal 1, Session.count
    assert cookies[:tg_session].present?
  end

  test "sign_out refuses a form post and leaves the visitor signed in" do
    post auth_sign_in_path, params: {
      jwt: FirebaseTokenHelper.token({"sub" => "uid-l3-out", "email" => "l3.out@example.com"})
    }, as: :json
    assert_equal 1, Session.count

    post auth_sign_out_path

    assert_response :unsupported_media_type
    assert_equal 1, Session.count
    assert cookies[:tg_session].present?
  end

  test "check_provider refuses a form-encoded body" do
    post auth_check_provider_path, params: {email: users(:google_user).email}

    assert_response :unsupported_media_type
  end
end
