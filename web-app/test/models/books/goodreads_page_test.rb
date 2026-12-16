require "test_helper"

# == Schema Information
#
# Table name: books_goodreads_pages
#
#  id                        :bigint           not null, primary key
#  asin                      :string
#  authors                   :jsonb            not null
#  cover_url                 :string
#  description               :text
#  fetched_at                :datetime         not null
#  format                    :string
#  genres                    :jsonb            not null
#  http_status               :integer
#  isbn10                    :string
#  isbn13                    :string
#  original_publication_year :integer
#  outcome                   :integer          not null
#  page_count                :integer
#  parser_version            :integer
#  series                    :jsonb            not null
#  source                    :integer          default("fetched"), not null
#  title                     :string
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  best_book_id              :bigint
#  goodreads_book_id         :bigint           not null
#
# Indexes
#
#  index_books_goodreads_pages_on_goodreads_book_id  (goodreads_book_id) UNIQUE
#
module Books
  class GoodreadsPageTest < ActiveSupport::TestCase
    test "found and not-found pages are conclusive; blocked and unparseable ones are fetched again" do
      blocked = GoodreadsPage.create!(goodreads_book_id: 1, outcome: :blocked, fetched_at: Time.current)
      unparseable = GoodreadsPage.create!(goodreads_book_id: 2, outcome: :unparseable, fetched_at: Time.current)

      assert_equal [books_goodreads_pages(:war_and_peace_page), books_goodreads_pages(:invented_page)].sort_by(&:id),
        GoodreadsPage.conclusive.order(:id).to_a
      assert_equal [true, true, false, false],
        [books_goodreads_pages(:war_and_peace_page), books_goodreads_pages(:invented_page), blocked, unparseable].map(&:conclusive?)
    end

    test "an answer Goodreads gave us settles a book; a page copied from the old site does not, nor does a failed fetch" do
      copied = GoodreadsPage.create!(goodreads_book_id: 1, source: :legacy, outcome: :found, fetched_at: Time.current)
      blocked = GoodreadsPage.create!(goodreads_book_id: 2, outcome: :blocked, fetched_at: Time.current)
      unparseable = GoodreadsPage.create!(goodreads_book_id: 3, outcome: :unparseable, fetched_at: Time.current)
      answers = [books_goodreads_pages(:war_and_peace_page), books_goodreads_pages(:invented_page)]

      assert_equal answers.sort_by(&:id), GoodreadsPage.authoritative.order(:id).to_a
      assert_equal [true, true, false, false, false], [*answers, copied, blocked, unparseable].map(&:authoritative?)
    end

    test "one page per Goodreads id" do
      duplicate = GoodreadsPage.new(goodreads_book_id: 656, outcome: :found, fetched_at: Time.current)

      assert_not duplicate.valid?
      assert_includes duplicate.errors[:goodreads_book_id], "has already been taken"
    end

    test "the HTML is kept gzipped on the private imports service" do
      page = books_goodreads_pages(:war_and_peace_page)

      page.html.attach(io: StringIO.new(Zlib.gzip("<html>656</html>")), filename: "goodreads-656.html.gz",
        content_type: "application/gzip", identify: false)

      assert_equal "private_imports", page.html.blob.service_name
      assert_equal "<html>656</html>", Zlib.gunzip(page.html.download)
    end

    test "contributors read the authors column; a missing role is unknown" do
      page = GoodreadsPage.new(authors: [{"name" => "Leo Tolstoy", "role" => "Author", "primary" => true},
        {"name" => "Brett Helquist", "role" => nil, "primary" => false}])

      assert_equal [["Leo Tolstoy", "Author", true], ["Brett Helquist", nil, false]],
        page.contributors.map { |contributor| [contributor.name, contributor.role, contributor.primary] }
    end
  end
end
