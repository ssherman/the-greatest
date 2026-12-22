# The change-password page. Read only: the password lives in Firebase and is
# changed there by the browser (books/change_password_controller.js), so there
# is no write action here and Rails never receives a password.
class Books::My::PasswordsController < ApplicationController
  include Cacheable

  layout "books/application"

  before_action :prevent_caching
  before_action :require_signed_in!

  # external_provider is the method last used to sign in. Anything that is not a
  # social provider, including a row with none recorded, gets the form.
  def show
    @social_provider_label = Services::AuthProviderRegistry.all.dig(current_user.external_provider, "label")
    @account_email = firebase_password_email || current_user.email
  end

  private

  # users.email is never rewritten on sign-in, so it can differ from the address
  # the Firebase password belongs to.
  def firebase_password_email
    current_user.provider_data&.dig("password", "email").presence
  end
end
