require "test_helper"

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
class BuyLinkTest < ActiveSupport::TestCase
  test "amazon url uses the partner tag" do
    previous = ENV["AMAZON_PRODUCT_API_PARTNER_KEY"]
    ENV["AMAZON_PRODUCT_API_PARTNER_KEY"] = "tag-20"
    link = BuyLink.new(store: :amazon, code: "0385474547", status: :available)
    assert_equal "https://www.amazon.com/dp/0385474547?tag=tag-20&linkCode=osi&th=1&psc=1", link.url
  ensure
    ENV["AMAZON_PRODUCT_API_PARTNER_KEY"] = previous
  end

  test "bookshop url uses the affiliate id" do
    link = BuyLink.new(store: :bookshop_org, code: "9780385474542")
    assert_equal "https://bookshop.org/a/105133/9780385474542", link.url
  end

  test "pinned code wins over code" do
    link = BuyLink.new(store: :bookshop_org, code: "9780000000001", pinned_code: "9780385474542")
    assert_equal "9780385474542", link.effective_code
    assert link.displayable?
  end

  test "displayable rules" do
    refute BuyLink.new(store: :amazon, code: "X", status: :unchecked).displayable?
    assert BuyLink.new(store: :amazon, code: "X", status: :available).displayable?
    refute BuyLink.new(store: :amazon, code: "X", status: :available, hidden: true).displayable?
    assert BuyLink.new(store: :bookshop_org, code: "978A", legacy_code: "978A", status: :unchecked).displayable?
    refute BuyLink.new(store: :bookshop_org, code: "978B", legacy_code: "978A", status: :unchecked).displayable?
    refute BuyLink.new(store: :bookshop_org, code: nil, legacy_code: "978A", status: :unavailable).displayable?
  end

  test "for_display orders bookshop before amazon and drops non-displayable" do
    amazon = BuyLink.new(store: :amazon, code: "X", status: :available)
    bookshop = BuyLink.new(store: :bookshop_org, code: "978A", status: :available)
    hidden = BuyLink.new(store: :bookshop_org, code: "978A", status: :available, hidden: true)
    assert_equal [bookshop, amazon], BuyLink.for_display([amazon, bookshop])
    assert_equal [amazon], BuyLink.for_display([amazon, hidden])
  end

  test "one row per purchasable and store" do
    book = books_books(:got)
    assert_raises(ActiveRecord::RecordNotUnique) do
      BuyLink.new(purchasable: book, store: :amazon, code: "DUPLICATE").save!(validate: false)
    end
  end

  test "a pinned code must be in its store's normalized form" do
    book = books_books(:got)
    assert BuyLink.new(purchasable: book, store: :amazon, pinned_code: "B0ABCDEFGH").valid?
    assert_not BuyLink.new(purchasable: book, store: :amazon, pinned_code: "B0XXXX?tag=other#").valid?
    assert_not BuyLink.new(purchasable: book, store: :amazon, pinned_code: "b0abcdefgh").valid?
    assert_not BuyLink.new(purchasable: book, store: :bookshop_org, pinned_code: "978-0-14-044793-4").valid?
    assert BuyLink.new(purchasable: book, store: :bookshop_org, pinned_code: "9780140447934").valid?
  end
end
