# == Schema Information
#
# Table name: buy_links
#
#  id               :bigint           not null, primary key
#  checked_at       :datetime
#  code             :string
#  hidden           :boolean          default(FALSE), not null
#  legacy_code      :string
#  pinned_code      :string
#  purchasable_type :string           not null
#  status           :integer          default("unchecked"), not null
#  store            :integer          not null
#  variantable_type :string
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  purchasable_id   :bigint           not null
#  variantable_id   :bigint
#
# Indexes
#
#  index_buy_links_on_purchasable_and_store                (purchasable_type,purchasable_id,store) UNIQUE
#  index_buy_links_on_store_and_status_and_checked_at      (store,status,checked_at)
#  index_buy_links_on_variantable_type_and_variantable_id  (variantable_type,variantable_id)
#
class BuyLink < ApplicationRecord
  DISPLAY_ORDER = %w[bookshop_org amazon].freeze

  belongs_to :purchasable, polymorphic: true
  belongs_to :variantable, polymorphic: true, optional: true

  enum :store, {amazon: 0, bookshop_org: 1}
  enum :status, {unchecked: 0, available: 1, unavailable: 2}

  # Displayable links, Bookshop.org first.
  def self.for_display(links)
    links.select(&:displayable?).sort_by { |link| DISPLAY_ORDER.index(link.store) || DISPLAY_ORDER.size }
  end

  validate :pinned_code_is_normalized, if: -> { pinned_code.present? }

  def effective_code
    pinned_code.presence || code
  end

  def url
    return if effective_code.blank?
    BuyLinks::Stores.for(store).url_for(effective_code)
  end

  def display_name
    BuyLinks::Stores.for(store).display_name
  end

  def displayable?
    return false if hidden? || effective_code.blank?
    return true if pinned_code.present?

    case store
    when "amazon" then available?
    when "bookshop_org" then available? || (unchecked? && code == legacy_code)
    else false
    end
  end

  private

  # A pinned row is always displayable and exempt from every check, so the code
  # must already be in its store's bare form.
  def pinned_code_is_normalized
    return if BuyLinks::Stores.for(store).normalize_code(pinned_code) == pinned_code
    errors.add(:pinned_code, "is not a valid code for #{store}")
  end
end
