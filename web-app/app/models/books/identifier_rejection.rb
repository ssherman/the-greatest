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
# An admin's permanent "this identifier does not belong to this book" verdict.
# The key is (book, family, normalised value); Services::Books::IdentifierRejections
# turns a raw identifier into that key and checks writes against it.
class Books::IdentifierRejection < ApplicationRecord
  enum :family, {
    isbn: 0, asin: 1, ean13: 2, goodreads: 3, openlibrary_work: 4, openlibrary_edition: 5,
    oclc: 6, wikidata: 7, librarything: 8, google: 9, bookshop: 10
  }

  belongs_to :book, class_name: "Books::Book"
  belongs_to :rejected_by, class_name: "User"

  validates :value, presence: true
  validates :note, presence: true
  validates :value, uniqueness: {scope: [:book_id, :family]}
end
