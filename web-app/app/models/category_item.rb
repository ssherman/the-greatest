# == Schema Information
#
# Table name: category_items
#
#  id          :bigint           not null, primary key
#  item_type   :string           not null
#  source      :integer          default("legacy"), not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  category_id :bigint           not null
#  item_id     :bigint           not null
#
# Indexes
#
#  index_category_items_on_category_id                            (category_id)
#  index_category_items_on_category_id_and_item_type_and_item_id  (category_id,item_type,item_id) UNIQUE
#  index_category_items_on_item_type_and_item_id                  (item_type,item_id)
#
# Foreign Keys
#
#  fk_rails_...  (category_id => categories.id)
#
class CategoryItem < ApplicationRecord
  belongs_to :category, counter_cache: :item_count, inverse_of: :category_items
  belongs_to :item, polymorphic: true

  # Why the link exists directly. `inherited` rows exist only because a more
  # specific location is linked to the same item; Categories::AncestorReconciler
  # owns them. prefix: true is required -- an unprefixed `inherited` scope would
  # override Ruby's Class#inherited hook.
  enum :source, {legacy: 0, admin: 1, inherited: 2, goodreads: 3, worldcat: 4, ai: 5}, prefix: true

  scope :direct, -> { where.not(source: :inherited) }

  # Search indexing callbacks - reindex the associated item when categories change
  after_save :queue_item_for_reindexing
  after_destroy :queue_item_for_reindexing
  # after_commit :queue_item_for_reindexing, on: [:create, :update]
  # after_commit :queue_item_for_reindexing, on: :destroy

  # Validations
  validates :category_id, uniqueness: {scope: [:item_type, :item_id]}
  validate :one_book_type, on: :create

  # Scopes
  scope :for_item_type, ->(type) { where(item_type: type) }
  scope :for_category_type, ->(category_type) { joins(:category).where(categories: {type: category_type}) }

  # A book of poems or a sacred text holds Poetry or Religion & Spirituality and
  # neither Fiction nor Nonfiction, on purpose: readers write in angrily when the
  # Bible gets either label. An outside source or a merged duplicate must not add
  # one to such a book; the categories judge, a researched answer or an admin may.
  NO_BOOK_TYPE_GENRES = ["Poetry", "Religion & Spirituality"].freeze

  def self.no_book_type?(book)
    names = where(item: book).joins(:category).where(categories: {category_type: :genre}).pluck("categories.name")
    names.intersect?(NO_BOOK_TYPE_GENRES) && !names.intersect?(::Books::Book::BOOK_TYPE_CATEGORY_NAMES)
  end

  # The other label when this link would make a book both Fiction and Nonfiction.
  def self.conflicting_book_type(item, category)
    names = ::Books::Book::BOOK_TYPE_CATEGORY_NAMES
    return unless item.is_a?(::Books::Book) && category&.genre? && names.include?(category.name)

    where(item: item).joins(:category)
      .where(categories: {category_type: :genre, name: names - [category.name]}).pick("categories.name")
  end

  private

  def one_book_type
    other = self.class.conflicting_book_type(item, category)
    errors.add(:base, "This book is already #{other}. A book is Fiction or Nonfiction, never both.") if other
  end

  def queue_item_for_reindexing
    # Only queue if the item is searchable and includes category_ids in its index
    return unless item_supports_category_indexing?

    # Always queue - let the Sidekiq job handle missing items gracefully
    SearchIndexRequest.create!(parent: item, action: :index_item)
  end

  def item_supports_category_indexing?
    # Check if item responds to as_indexed_json and includes category_ids
    return false unless item&.respond_to?(:as_indexed_json)

    indexed_data = item.as_indexed_json
    indexed_data.is_a?(Hash) && indexed_data.key?(:category_ids)
  rescue => e
    # If as_indexed_json fails for any reason, don't queue
    Rails.logger.warn "Failed to check category indexing support for #{item_type} ID #{item_id}: #{e.message}"
    false
  end
end
