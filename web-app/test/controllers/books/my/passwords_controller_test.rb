require "test_helper"

class Books::My::PasswordsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @host = Rails.application.config.domains[:books]
  end

  test "signed out is redirected" do
    get_page

    assert_redirected_to "/"
  end

  test "a password account gets the form and the page is no-store" do
    sign_in_as users(:password_user), stub_auth: true

    get_page

    assert_response :success
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_nil assigned("social_provider_label")
    assert_equal "passworduser@example.com", assigned("account_email")
    assert_select "[data-testid=change-password-form] input[type=password]", 2
  end

  test "a social account gets its provider's label and no form" do
    sign_in_as users(:google_user), stub_auth: true

    get_page

    assert_response :success
    assert_equal "Google", assigned("social_provider_label")
    assert_select "[data-testid=change-password-form] input[type=password]", 0
  end

  test "an account with no recorded provider gets the form" do
    user = users(:regular_user)
    sign_in_as user, stub_auth: true
    user.update!(external_provider: nil)

    get_page

    assert_response :success
    assert_nil assigned("social_provider_label")
    assert_select "[data-testid=change-password-form] input[type=password]", 2
  end

  test "the address Firebase knows wins over the users row" do
    user = users(:password_user)
    sign_in_as user, stub_auth: true
    user.update!(provider_data: {"password" => {"email" => "firebase@example.com"}})

    get_page

    assert_equal "firebase@example.com", assigned("account_email")
  end

  # A named input would put the password in the address bar if the form were
  # submitted before the Stimulus controller connects.
  test "password inputs carry no name" do
    sign_in_as users(:password_user), stub_auth: true

    get_page

    assert_select "[data-testid=change-password-form] input[type=password]", 2
    assert_select "[data-testid=change-password-form] input[type=password][name]", 0
  end

  test "is not served on another site" do
    get "/my/password", headers: {"HOST" => Rails.application.config.domains[:music]}

    assert_response :not_found
  end

  private

  def get_page
    get "/my/password", headers: {"HOST" => @host}
  end

  def assigned(key)
    @controller.view_assigns.fetch(key)
  end
end
