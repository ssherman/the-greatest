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
# What an author's last duplicate check saw, so the next one runs only when something changed.
# `checked_at` is null until a check has finished; `attempted_at` is set while one runs or after
# it failed, and cleared on success.
class Books::AuthorDuplicateCheck < ApplicationRecord
  belongs_to :author, class_name: "Books::Author", inverse_of: :duplicate_check
  belongs_to :ai_chat, optional: true
end
