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
#  index_users_on_lower_email                (lower((email)::text))
#  index_users_on_stripe_customer_id         (stripe_customer_id)
#
class User < ApplicationRecord
  serialize :provider_data, coder: JSON

  # Associations
  has_many :ranking_configurations, dependent: :destroy
  has_many :penalties, dependent: :destroy
  has_many :ai_chats, dependent: :destroy
  has_many :submitted_lists, class_name: "List", foreign_key: :submitted_by_id, dependent: :nullify
  has_many :submitted_external_links, class_name: "ExternalLink", foreign_key: :submitted_by_id, dependent: :nullify
  has_many :domain_roles, dependent: :destroy
  has_many :user_lists, dependent: :destroy
  has_many :user_list_items, through: :user_lists
  has_many :saved_searches, dependent: :destroy
  has_many :recommendation_configs, dependent: :destroy
  has_many :reviews, dependent: :destroy
  has_many :memberships, dependent: :nullify
  has_many :books_reading_goals, class_name: "Books::ReadingGoal", dependent: :destroy
  has_one :books_profile, class_name: "Books::Profile", dependent: :destroy
  has_many :api_tokens, dependent: :destroy
  has_many :oauth_connections, dependent: :destroy
  has_many :sessions, dependent: :destroy
  has_many :goodreads_imports, class_name: "Books::GoodreadsImport", dependent: :destroy
  has_many :reviewed_goodreads_imports, class_name: "Books::GoodreadsImport", foreign_key: :reviewed_by_id,
    dependent: :nullify
  has_many :book_submissions, class_name: "Books::BookSubmission", dependent: :nullify
  has_many :merged_book_snapshots, class_name: "Books::MergeSnapshot", foreign_key: :merged_by_id,
    dependent: :nullify
  has_many :undone_book_snapshots, class_name: "Books::MergeSnapshot", foreign_key: :undone_by_id,
    dependent: :nullify
  has_many :reviewed_book_submissions, class_name: "Books::BookSubmission", foreign_key: :reviewed_by_id,
    dependent: :nullify
  has_many :claimed_book_submissions, class_name: "Books::BookSubmission", foreign_key: :claimed_by_id,
    dependent: :nullify

  # Every foreign key into users needs one of these. Postgres rejects a DELETE
  # that would orphan a referencing row, so a missing has_many turns
  # Admin::UsersController#destroy into an ActiveRecord::InvalidForeignKey 500
  # rather than anything an admin can act on. corrections and donations were
  # already in that state before these were added.
  #
  # :nullify, not :destroy, wherever the row outlives its submitter: a contact
  # message carries its own snapshotted email, a correction is a suggestion
  # about the data rather than about the person, and a donation is a financial
  # record. news_posts is the exception -- its user_id is NOT NULL and its
  # belongs_to is required, so nullify would only trade the foreign-key error
  # for a not-null one.
  has_many :contact_messages, dependent: :nullify
  has_many :corrections, dependent: :nullify
  has_many :claimed_lists, class_name: "List", foreign_key: :claimed_by_id, dependent: :nullify, inverse_of: :claimed_by
  has_many :claimed_corrections, class_name: "Correction", foreign_key: :claimed_by_id, dependent: :nullify, inverse_of: :claimed_by
  has_many :resolved_corrections, class_name: "Correction", foreign_key: :resolved_by_id, dependent: :nullify
  has_many :donations, dependent: :nullify
  has_many :granted_memberships, class_name: "Membership", foreign_key: :granted_by_id, dependent: :nullify
  has_many :claimed_duplicate_candidates, class_name: "DuplicateCandidate", foreign_key: :claimed_by_id, dependent: :nullify, inverse_of: :claimed_by
  has_many :claimed_match_decisions, class_name: "MatchDecision", foreign_key: :claimed_by_id, dependent: :nullify, inverse_of: :claimed_by
  has_many :reviewed_match_decisions, class_name: "MatchDecision", foreign_key: :reviewed_by_id, dependent: :nullify
  has_many :resolved_duplicate_candidates, class_name: "DuplicateCandidate", foreign_key: :resolved_by_id, dependent: :nullify
  has_many :claimed_enrichment_requests, class_name: "EnrichmentRequest", foreign_key: :claimed_by_id, dependent: :nullify
  has_many :resolved_enrichment_requests, class_name: "EnrichmentRequest", foreign_key: :resolved_by_id, dependent: :nullify
  has_many :news_posts, dependent: :destroy
  has_many :decided_alternate_titles, class_name: "::AlternateTitle", foreign_key: :decided_by_user_id, dependent: :nullify

  enum :role, [:user, :admin, :editor]
  enum :external_provider, [:facebook, :twitter, :google, :apple, :password]

  # person: a human who signs in through Firebase. service: an internal
  # principal (the Python agent framework) that holds API tokens and nothing
  # else -- it cannot sign in (UserAuthenticationService scopes every lookup to
  # .person), has no membership, and gets the system rate tier.
  enum :account_kind, {person: 0, service: 1}

  SERVICE_ACCOUNT_EMAIL_DOMAIN = "service-accounts.thegreatest.invalid"
  SERVICE_ACCOUNT_NAME_FORMAT = /\A[a-z0-9-]+\z/

  # RFC 2606 reserves .invalid: the address can never resolve, so no identity
  # provider can ever assert it and the email-linking path can never match it.
  def self.service_account_email(name) = "#{name}@#{SERVICE_ACCOUNT_EMAIL_DOMAIN}"

  after_create :create_default_user_lists, unless: :service?

  # Presence is conditional on the provider, not on auth_uid: password users
  # hold an auth_uid too, so keying on it would exempt exactly the accounts
  # that must have an email. A nil external_provider also stays required --
  # nothing identifies such a row.
  #
  # allow_nil on uniqueness is not optional. Rails compares `email IS NULL`,
  # so a second nil-email row collides with the first even though Postgres
  # permits any number of NULLs. Verified on users#1 (a V1 twitter row), which
  # fails today with BOTH "can't be blank" and "has already been taken".
  validates :email, presence: true, unless: :external_oauth_account?
  # Uniqueness only when the address changes: the table has no unique index and holds
  # exact-duplicate rows (docs/features/authentication.md). Checking an
  # unchanged address made those rows impossible to save at all, and every
  # sign-in saves the row, so their owners were locked out.
  validates :email, uniqueness: {allow_nil: true}, if: :will_save_change_to_email?
  validates :role, presence: true
  validates :email_verified, inclusion: {in: [true, false]}
  validates :confirmation_token, uniqueness: true, allow_nil: true

  def default_user_list_for(user_list_class, list_type)
    user_list_class.where(user: self).find_by(list_type: list_type)
  end

  # One indexed exists? against one table. This is the whole entitlement check --
  # there is deliberately no caching layer, no cookie, and no denormalised
  # boolean on users, because every one of those is a second source of truth.
  def member? = memberships.granting_access.exists?

  # The row a member's status is displayed from. Ordered so a Stripe row wins
  # over a comp when someone has both -- the Stripe row is the one with a
  # renewal date and a portal to manage.
  def granting_membership
    memberships.granting_access.order(:source, current_period_end: :desc).first
  end

  # Any provider other than password. Derived from the enum rather than a
  # second hardcoded list, so adding a provider cannot leave this behind --
  # a new OAuth provider should get email-optional treatment automatically,
  # not by remembering to add it here too.
  #
  # This looks like it contradicts
  # AuthenticationService::TRUSTED_EMAIL_PROVIDERS, which is deliberately
  # enumerated because "anything that is not password" is exactly the shape
  # that constant avoids. It doesn't: that list is a trust boundary, where a
  # wrong entry grants account access to someone who does not control the
  # address. This is a presence validation, where a wrong entry only permits
  # a null email column on a row nothing else can reach by that address. The
  # two rules guard against opposite failure modes, so they deliberately use
  # opposite strategies -- derive here, enumerate there.
  def external_oauth_account?
    external_provider.present? && !password?
  end

  # Email confirmation methods
  def confirmed?
    confirmed_at.present?
  end

  def confirm_email!
    update!(
      confirmed_at: Time.current,
      confirmation_token: nil,
      email_verified: true
    )
  end

  def generate_confirmation_token!
    update!(
      confirmation_token: SecureRandom.urlsafe_base64(32),
      confirmation_sent_at: Time.current
    )
  end

  def confirmation_token_expired?
    return false if confirmation_sent_at.nil?

    confirmation_sent_at < 24.hours.ago
  end

  # Domain-scoped authorization methods

  # Returns DomainRole for the given domain, or nil
  def domain_role_for(domain)
    domain_roles.find_by(domain: domain)
  end

  # Check if user has any access to domain
  def can_access_domain?(domain)
    return true if admin? # global admin bypasses
    domain_role_for(domain).present?
  end

  # Permission level checks for a domain
  def can_read_in_domain?(domain)
    return true if admin?
    domain_role_for(domain)&.can_read? || false
  end

  def can_write_in_domain?(domain)
    return true if admin?
    domain_role_for(domain)&.can_write? || false
  end

  def can_delete_in_domain?(domain)
    return true if admin?
    domain_role_for(domain)&.can_delete? || false
  end

  def can_manage_domain?(domain)
    return true if admin?
    domain_role_for(domain)&.can_manage? || false
  end

  # Get permission level name for display
  def domain_permission_level(domain)
    return :super_admin if admin?
    domain_role_for(domain)&.permission_level&.to_sym
  end

  private

  def create_default_user_lists
    UserList.default_subclasses.each do |klass|
      klass.default_list_types.each do |list_type|
        klass.find_or_create_by!(user: self, list_type: list_type) do |list|
          list.name = klass.default_list_name_for(list_type)
        end
      end
    end
  end
end
