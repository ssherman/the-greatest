# == Schema Information
#
# Table name: ranking_configurations
#
#  id                                 :bigint           not null, primary key
#  algorithm_version                  :integer          default(1), not null
#  apply_list_dates_penalty           :boolean          default(TRUE), not null
#  archived                           :boolean          default(FALSE), not null
#  bonus_pool_percentage              :decimal(10, 2)   default(3.0), not null
#  description                        :text
#  exponent                           :decimal(10, 2)   default(3.0), not null
#  global                             :boolean          default(TRUE), not null
#  inherit_penalties                  :boolean          default(TRUE), not null
#  last_refresh_error                 :text
#  last_refreshed_at                  :datetime
#  list_limit                         :integer
#  max_list_dates_penalty_age         :integer          default(50)
#  max_list_dates_penalty_percentage  :integer          default(80)
#  min_list_weight                    :integer          default(1), not null
#  name                               :string           not null
#  needs_refresh                      :boolean          default(FALSE), not null
#  primary                            :boolean          default(FALSE), not null
#  primary_mapped_list_cutoff_limit   :integer
#  published_at                       :datetime
#  refresh_requested_at               :datetime
#  refresh_status                     :integer          default("idle"), not null
#  secondary_mapped_list_cutoff_limit :integer
#  type                               :string           not null
#  typical_list_length                :integer
#  user_shared                        :boolean          default(FALSE), not null
#  voter_count_curve_exponent         :decimal(10, 2)   default(1.5), not null
#  voter_count_full_credit            :integer
#  year                               :integer
#  created_at                         :datetime         not null
#  updated_at                         :datetime         not null
#  inherited_from_id                  :bigint
#  primary_mapped_list_id             :bigint
#  secondary_mapped_list_id           :bigint
#  user_id                            :bigint
#
# Indexes
#
#  index_ranking_configurations_on_books_year                (year) UNIQUE WHERE (((type)::text = 'Books::RankingConfiguration'::text) AND global AND (NOT archived) AND (year IS NOT NULL))
#  index_ranking_configurations_on_inherited_from_id         (inherited_from_id)
#  index_ranking_configurations_on_primary_mapped_list_id    (primary_mapped_list_id)
#  index_ranking_configurations_on_secondary_mapped_list_id  (secondary_mapped_list_id)
#  index_ranking_configurations_on_type_and_global           (type,global)
#  index_ranking_configurations_on_type_and_primary          (type,primary)
#  index_ranking_configurations_on_type_and_user_id          (type,user_id)
#  index_ranking_configurations_on_user_id                   (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (inherited_from_id => ranking_configurations.id)
#  fk_rails_...  (primary_mapped_list_id => lists.id)
#  fk_rails_...  (secondary_mapped_list_id => lists.id)
#  fk_rails_...  (user_id => users.id)
#
class RankingConfiguration < ApplicationRecord
  # How many configurations one user may own per type (books, albums, songs, ...).
  MAX_PER_USER = 5

  # An in-progress refresh older than this is treated as abandoned -- the worker
  # was killed before its rescue could run -- and may be claimed again.
  REFRESH_STALE_AFTER = 1.hour

  # The median the weight calculator and the audit prompts fall back to when a
  # median-mode ranking has no list with a counted number_of_voters.
  DEFAULT_MEDIAN_VOTER_COUNT = 50

  # How the voter-count penalty is anchored: `fixed` is true when the ranking
  # names its own full-credit number (and curve exponent), false when the
  # number is the median of the ranking's lists (exponent is nil then).
  VoterCountRule = Data.define(:fixed, :full_credit, :exponent) do
    def fixed?
      fixed
    end
  end

  # The list length the position bonus is scaled by: `fixed` is true when the
  # ranking names its own number, false when it is the median of every list of
  # its type. A fixed number is what stops newly added lists from rescoring the
  # ones already ranked.
  ListLengthRule = Data.define(:fixed, :length) do
    def fixed?
      fixed
    end
  end

  # The attributes a user can tune and that change the computed result. Editing
  # any of these marks a user-owned configuration as needing a refresh.
  RANKING_SETTINGS = %w[
    exponent bonus_pool_percentage min_list_weight apply_list_dates_penalty
    max_list_dates_penalty_age max_list_dates_penalty_percentage
    voter_count_full_credit voter_count_curve_exponent typical_list_length
  ].freeze

  enum :refresh_status, {idle: 0, queued: 1, running: 2, failed: 3}, prefix: :refresh

  # Associations
  belongs_to :inherited_from, class_name: "RankingConfiguration", optional: true, inverse_of: :inherited_configurations
  belongs_to :user, optional: true
  belongs_to :primary_mapped_list, class_name: "List", optional: true
  belongs_to :secondary_mapped_list, class_name: "List", optional: true

  has_many :inherited_configurations, class_name: "RankingConfiguration", foreign_key: :inherited_from_id, dependent: :nullify, inverse_of: :inherited_from
  # delete_all, not destroy: RankedItem/RankedList have no callbacks, counter
  # caches, touches or other dependents, and a destroyed configuration can own
  # ~21k ranked_items -- one DELETE beats one DELETE per row.
  has_many :ranked_items, dependent: :delete_all
  has_many :ranked_lists, dependent: :delete_all
  # An archive outlives the configuration it was captured from (FK is ON DELETE SET NULL).
  has_many :ranking_archives, dependent: :nullify
  has_many :penalty_applications, dependent: :destroy, inverse_of: :ranking_configuration
  has_many :penalties, through: :penalty_applications, inverse_of: :ranking_configurations
  has_one :csv_export, dependent: :destroy

  # Validations
  validates :name, presence: true, length: {maximum: 255}
  validates :algorithm_version, presence: true, numericality: {only_integer: true, greater_than: 0}
  validates :exponent, presence: true, numericality: {greater_than: 0, less_than_or_equal_to: 10}
  validates :bonus_pool_percentage, presence: true, numericality: {greater_than_or_equal_to: 0, less_than_or_equal_to: 100}
  validates :min_list_weight, presence: true, numericality: {only_integer: true}
  validates :list_limit, numericality: {only_integer: true, greater_than: 0}, allow_nil: true
  validates :max_list_dates_penalty_age, numericality: {only_integer: true, greater_than: 0, less_than_or_equal_to: 200}, allow_nil: true
  validates :max_list_dates_penalty_percentage, numericality: {only_integer: true, greater_than: 0, less_than_or_equal_to: 100}, allow_nil: true
  validates :primary_mapped_list_cutoff_limit, numericality: {only_integer: true, greater_than: 0}, allow_nil: true
  validates :secondary_mapped_list_cutoff_limit, numericality: {only_integer: true, greater_than: 0}, allow_nil: true
  validates :year, numericality: {only_integer: true, greater_than: 0}, allow_nil: true
  validates :voter_count_full_credit, numericality: {only_integer: true, greater_than_or_equal_to: 2, less_than_or_equal_to: 1_000_000}, allow_nil: true
  validates :voter_count_curve_exponent, presence: true, numericality: {greater_than: 0, less_than_or_equal_to: 10}
  validates :typical_list_length, numericality: {only_integer: true, greater_than_or_equal_to: 2, less_than_or_equal_to: 10_000}, allow_nil: true

  # User-owned only. The books primary stores -50 and must stay valid; the
  # weight calculator floors at 0 anyway (see #weight_floor).
  validates :min_list_weight, numericality: {only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 100}, if: :user_owned?
  validates :description, length: {maximum: 1000}, if: :user_owned?

  # Custom validations
  validate :only_one_primary_per_type, if: :primary?
  validate :global_configurations_cannot_have_user
  validate :user_configurations_cannot_be_global
  validate :inherited_from_must_be_same_type, if: :inherited_from_id?
  validate :user_owned_cannot_be_primary, if: :primary?
  validate :user_owned_within_limit, on: :create, if: :user_owned?

  # Scopes
  scope :global, -> { where(global: true) }
  scope :user_specific, -> { where(global: false) }
  scope :primary, -> { where(primary: true) }
  scope :active, -> { where(archived: false) }
  scope :published, -> { where.not(published_at: nil) }
  scope :by_type, ->(type) { where(type: type) }
  # Live global per-year rankings. STI scopes this to the subclass it is called on.
  scope :year_rankings, -> { global.active.where(primary: false).where.not(year: nil) }

  # Class methods
  def self.default_primary
    global.primary.first
  end

  # Callbacks
  before_save :ensure_only_one_primary_per_type, if: :primary?

  # Instance methods

  # The plural noun this configuration ranks, for page copy. Defined per
  # subclass rather than derived from the class name because "Music::Albums"
  # would produce "albumses" and because the string is display text, which
  # belongs on the model.
  def media_noun_plural
    raise NotImplementedError, "#{self.class.name} must define #media_noun_plural"
  end

  # Whether this configuration can produce year rollup lists. Tested instead of
  # respond_to?(:generated_list_class), which would answer true everywhere --
  # the base class defines that method in order to raise from it.
  def supports_year_rollups?
    false
  end

  # The List subclass this configuration's generated year rollups belong to.
  def generated_list_class
    raise NotImplementedError, "#{self.class.name} must define #generated_list_class"
  end

  # Whether the year rollup lists this configuration generates carry
  # high_quality_source, which cuts a list's total penalty by a third. Books
  # dropped the flag on every list on 2026-12-04, its generated ones included;
  # the other domains keep it until someone decides otherwise for them.
  def generated_lists_high_quality?
    true
  end

  # The RankingArchive subclass that stores frozen copies of this configuration's
  # ranking, or nil where the domain has no archives.
  def ranking_archive_class
    nil
  end

  # Display noun for generated list names: "The 100 Greatest Books of 2025".
  def generated_list_noun
    media_noun_plural.capitalize
  end

  def default_primary?
    self.class.default_primary&.id == id
  end

  def user_owned?
    !global?
  end

  def refresh_in_progress?
    refresh_queued? || refresh_running?
  end

  def refresh_stale?
    refresh_in_progress? && refresh_requested_at.present? && refresh_requested_at < REFRESH_STALE_AFTER.ago
  end

  def refresh_claimable?
    !refresh_in_progress? || refresh_stale?
  end

  def published?
    published_at.present?
  end

  def inherited?
    inherited_from_id.present?
  end

  def can_inherit_from?(other_config)
    other_config.type == type && other_config.id != id
  end

  def clone_for_inheritance
    new_config = dup
    new_config.inherited_from_id = id
    new_config.primary = false
    new_config.published_at = nil

    # Clone penalty applications if inheritance is enabled
    if inherit_penalties?
      penalty_applications.each do |penalty_app|
        new_config.penalty_applications.build(
          penalty: penalty_app.penalty,
          value: penalty_app.value
        )
      end
    end

    new_config
  end

  def calculate_rankings
    calculator_service.call
  end

  def calculator_service
    @calculator_service ||= case type
    when "Books::RankingConfiguration"
      ItemRankings::Books::Calculator.new(self)
    when "Books::Authors::RankingConfiguration"
      ItemRankings::Books::Authors::Calculator.new(self)
    when "Movies::RankingConfiguration"
      ItemRankings::Movies::Calculator.new(self)
    when "Games::RankingConfiguration"
      ItemRankings::Games::Calculator.new(self)
    when "Music::Albums::RankingConfiguration"
      ItemRankings::Music::Albums::Calculator.new(self)
    when "Music::Songs::RankingConfiguration"
      ItemRankings::Music::Songs::Calculator.new(self)
    when "Music::Artists::RankingConfiguration"
      ItemRankings::Music::Artists::Calculator.new(self)
    else
      raise "Unknown ranking configuration type: #{type}"
    end
  end

  # The lowest weight a list on this configuration can actually land on.
  # min_list_weight is a stored setting and can be negative (books carries
  # -50), but WeightCalculatorV1#build_final_calculation caps total penalty at
  # 100% before flooring, so weight_after_penalty never drops below 0 --
  # making any negative min_list_weight unreachable. Mirrors that floor rather
  # than the raw column so callers never state an impossible minimum.
  def weight_floor
    [min_list_weight, 0].max
  end

  # The calculator, the audit prompts and the explainer read the voter-count
  # rule from here so they cannot drift apart.
  def voter_count_rule
    if voter_count_full_credit
      VoterCountRule.new(fixed: true, full_credit: voter_count_full_credit, exponent: voter_count_curve_exponent.to_f)
    else
      VoterCountRule.new(fixed: false, full_credit: median_voter_count, exponent: nil)
    end
  end

  # The calculator and the public explainer read the list length from here so
  # they cannot drift apart. A whole median is returned as an Integer because
  # the explainer prints it.
  def list_length_rule
    return ListLengthRule.new(fixed: true, length: typical_list_length) if typical_list_length

    median = List.median_list_count(type: type.sub("RankingConfiguration", "List"))
    ListLengthRule.new(fixed: false, length: (median == median.to_i) ? median.to_i : median)
  end

  def median_voter_count
    # Get all lists associated with this ranking configuration
    list_ids = ranked_lists.pluck(:list_id)
    lists = List.where(id: list_ids)
    numbers = lists.where.not(number_of_voters: nil).pluck(:number_of_voters).sort

    # Condense all 1s into a single 1 (as per original logic)
    if numbers.include?(1)
      numbers = numbers.reject { |n| n == 1 } + [1]
      numbers = numbers.sort  # Re-sort after condensation
    end

    return nil if numbers.empty?

    Rails.logger.debug "Median voter count calculation - numbers: #{numbers.inspect}"
    len = numbers.length
    if len.odd?
      numbers[len / 2]
    else
      (numbers[len / 2 - 1] + numbers[len / 2]) / 2.0
    end
  end

  private

  def only_one_primary_per_type
    existing_primary = self.class.where(type: type, primary: true)
    existing_primary = existing_primary.where.not(id: id) if persisted?

    if existing_primary.exists?
      errors.add(:primary, "can only have one primary configuration per type")
    end
  end

  def global_configurations_cannot_have_user
    if global? && user_id.present?
      errors.add(:user_id, "global configurations cannot have a user")
    end
  end

  def user_configurations_cannot_be_global
    if !global? && user_id.blank?
      errors.add(:user_id, "user-specific configurations must have a user")
    end
  end

  def inherited_from_must_be_same_type
    if inherited_from && inherited_from.type != type
      errors.add(:inherited_from, "must be the same type")
    end
  end

  def ensure_only_one_primary_per_type
    return unless primary?

    self.class.where(type: type, primary: true)
      .where.not(id: id)
      .update_all(primary: false)
  end

  def user_owned_cannot_be_primary
    errors.add(:primary, "cannot be set on a user-owned configuration") if user_owned?
  end

  def user_owned_within_limit
    return if user_id.blank?

    owned = RankingConfiguration.where(type: type, user_id: user_id).count
    errors.add(:base, "You can have at most #{MAX_PER_USER} rankings") if owned >= MAX_PER_USER
  end
end
