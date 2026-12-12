require "test_helper"

# == Schema Information
#
# Table name: books_identifier_rejections
#
#  id             :bigint           not null, primary key
#  family         :integer          not null
#  note           :text             not null
#  removed_rows   :jsonb            not null
#  value          :string           not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  book_id        :bigint           not null
#  rejected_by_id :bigint           not null
#
# Indexes
#
#  idx_on_book_id_family_value_90ab4730d1               (book_id,family,value) UNIQUE
#  index_books_identifier_rejections_on_book_id         (book_id)
#  index_books_identifier_rejections_on_rejected_by_id  (rejected_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (book_id => books_books.id)
#  fk_rails_...  (rejected_by_id => users.id)
#
module Books
  class IdentifierRejectionTest < ActiveSupport::TestCase
    setup do
      @attrs = {book: books_books(:war_and_peace), family: :isbn, value: "9780544273443",
                note: "Tolkien's ISBN", rejected_by: users(:admin_user)}
    end

    test "is valid with a book, family, value, note and rejecter" do
      rejection = IdentifierRejection.new(@attrs)
      assert rejection.valid?
      assert_equal [], rejection.removed_rows
    end

    test "requires a note" do
      refute IdentifierRejection.new(@attrs.merge(note: "")).valid?
    end

    test "one rejection per book, family and value" do
      IdentifierRejection.create!(@attrs)
      refute IdentifierRejection.new(@attrs).valid?
      assert IdentifierRejection.new(@attrs.merge(book: books_books(:crime_and_punishment))).valid?
    end

    test "is destroyed with its book" do
      IdentifierRejection.create!(@attrs)
      assert_difference -> { IdentifierRejection.count }, -1 do
        books_books(:war_and_peace).identifier_rejections.destroy_all
      end
    end
  end
end
