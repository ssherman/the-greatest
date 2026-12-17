require "test_helper"

# == Schema Information
#
# Table name: books_author_duplicate_checks
#
#  id              :bigint           not null, primary key
#  attempted_at    :datetime
#  books_count     :integer          default(0), not null
#  checked_at      :datetime
#  latin_asked_at  :datetime
#  latin_key       :string
#  low_confidence  :jsonb            not null
#  pairs_raised    :integer          default(0), not null
#  seen_author_ids :bigint           default([]), not null, is an Array
#  seen_book_keys  :bigint           default([]), not null, is an Array
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  ai_chat_id      :bigint
#  author_id       :bigint           not null
#
# Indexes
#
#  index_books_author_duplicate_checks_on_ai_chat_id  (ai_chat_id)
#  index_books_author_duplicate_checks_on_author_id   (author_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (ai_chat_id => ai_chats.id) ON DELETE => nullify
#  fk_rails_...  (author_id => books_authors.id) ON DELETE => cascade
#
module Books
  class AuthorDuplicateCheckTest < ActiveSupport::TestCase
    test "defaults to empty arrays and zero counts, and one row per author" do
      author = Books::Author.create!(name: "Jane Quill")
      row = Books::AuthorDuplicateCheck.create!(author: author).reload

      assert_equal [[], [], 0, 0, []], [row.seen_book_keys, row.seen_author_ids, row.books_count, row.pairs_raised, row.low_confidence]
      assert_nil row.checked_at
      assert_raises(ActiveRecord::RecordNotUnique) { Books::AuthorDuplicateCheck.create!(author: author) }
    end

    test "deleting the author deletes the row" do
      author = Books::Author.create!(name: "Jane Quill")
      Books::AuthorDuplicateCheck.create!(author: author)

      assert_difference("Books::AuthorDuplicateCheck.count", -1) { author.destroy! }
    end
  end
end
