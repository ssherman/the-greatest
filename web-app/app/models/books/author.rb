# == Schema Information
#
# Table name: books_authors
#
#  id                    :bigint           not null, primary key
#  alternate_names       :string           default([]), not null, is an Array
#  birth_year            :integer
#  death_year            :integer
#  description           :text
#  exclude_from_rankings :boolean          default(FALSE), not null
#  gender                :integer
#  kind                  :integer          default("person"), not null
#  name                  :string           not null
#  name_keys             :string           default([]), not null, is an Array
#  provisional           :boolean          default(FALSE), not null
#  slug                  :string           not null
#  sort_name             :string
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#
# Indexes
#
#  index_books_authors_on_alternate_names  (alternate_names) USING gin
#  index_books_authors_on_gender           (gender)
#  index_books_authors_on_kind             (kind)
#  index_books_authors_on_lower_name       (lower((name)::text))
#  index_books_authors_on_name_keys        (name_keys) USING gin
#  index_books_authors_on_provisional      (provisional) WHERE provisional
#  index_books_authors_on_slug             (slug) UNIQUE
#
class Books::Author < ApplicationRecord
  include Describable
  include SearchIndexable

  after_commit :queue_books_for_reindexing, if: :saved_change_to_name?

  extend FriendlyId

  friendly_id :name, use: [:slugged, :finders]

  enum :kind, {person: 0, organization: 1, pseudonym: 2, collective: 3}
  enum :gender, {male: 0, female: 1, non_binary: 2, unspecified: 3}

  has_many :author_relationships, class_name: "Books::AuthorRelationship", foreign_key: :from_author_id, dependent: :destroy
  has_many :inverse_author_relationships, class_name: "Books::AuthorRelationship", foreign_key: :to_author_id, dependent: :destroy
  has_many :credits, class_name: "Books::Credit", dependent: :destroy
  has_many :book_authors, class_name: "Books::BookAuthor", dependent: :destroy
  has_many :books, through: :book_authors, class_name: "Books::Book"
  has_many :author_countries, class_name: "Books::AuthorCountry", dependent: :destroy
  has_many :countries, through: :author_countries, class_name: "Books::Country"
  has_many :identifiers, as: :identifiable, dependent: :destroy
  has_many :ai_chats, as: :parent, dependent: :destroy
  has_many :enrichments, as: :enrichable, dependent: :destroy
  has_many :match_decisions, as: :record, dependent: :nullify
  has_one :duplicate_check, class_name: "Books::AuthorDuplicateCheck", foreign_key: :author_id, inverse_of: :author, dependent: :delete
  has_many :cleared_fields, as: :clearable, dependent: :delete_all
  has_many :enrichment_requests, as: :enrichable, dependent: :delete_all
  has_many :images, as: :parent, dependent: :destroy
  has_one :primary_image, -> { where(primary: true) }, as: :parent, class_name: "Image"
  has_many :external_links, as: :parent, dependent: :destroy
  has_many :category_items, as: :item, dependent: :destroy, inverse_of: :item
  has_many :categories, through: :category_items, class_name: "Books::Category"
  has_many :ranked_items, as: :item, dependent: :destroy
  # Scoped to the primary AUTHOR ranking (Books::Authors::, not Books::). The
  # lambda runs once per query, not once per record, so a preload costs one
  # query for the batch and the value is always read live. Derived from
  # ranked_items, so Books::Author::Merger has nothing extra to migrate.
  has_one :primary_ranked_item,
    -> { where(ranking_configuration_id: Books::Authors::RankingConfiguration.default_primary&.id) },
    as: :item, class_name: "RankedItem"

  validates :name, presence: true
  validates :kind, presence: true

  # Same flag and contract as Books::Book.catalog.
  scope :catalog, -> { where(provisional: false) }

  before_validation :normalize_name
  before_validation :normalize_alternate_names
  before_validation :set_name_keys
  after_destroy { Services::BooksMigration::RedirectRecorder.deleted(item_type: "Books::Author", from_id: id) }

  def as_indexed_json
    {
      name: name,
      alternate_names: alternate_names,
      category_ids: categories.active.pluck(:id),
      provisional: provisional
    }
  end

  private

  def normalize_name
    return if name.blank?

    self.name = Services::Text::NameNormalizer.call(Services::Text::QuoteNormalizer.call(name))
  end

  def normalize_alternate_names
    self.alternate_names = Array(alternate_names)
      .map { |value| Services::Text::NameNormalizer.call(Services::Text::QuoteNormalizer.call(value)) }
      .compact_blank.uniq
  end

  # The finders' exact match compares these, GIN-indexed (see
  # Services::Text::PersonNameKey). Every write to name or alternate_names
  # saves through the model, so the keys cannot go stale.
  def set_name_keys
    self.name_keys = Services::Text::PersonNameKey.all([name, *Array(alternate_names)])
  end

  def queue_books_for_reindexing
    return if Services::BooksMigration.search_indexing_suppressed?

    book_ids.each do |book_id|
      SearchIndexRequest.create!(parent_type: "Books::Book", parent_id: book_id, action: :index_item)
    end
  end
end
