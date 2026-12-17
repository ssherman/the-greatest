# frozen_string_literal: true

# One list on a finished Goodreads import's summary: how many of the file's
# books are on it, and how many of them are new when only some are.
class Books::GoodreadsImports::ListCardComponent < ViewComponent::Base
  # count: a Services::Books::GoodreadsImports::ImportSummary::ListCount.
  def initialize(count:)
    @count = count
  end

  private

  attr_reader :count

  def list = count.list

  def icon_name = list.class.list_type_icons[list.list_type.to_sym]

  def books_line
    books = helpers.pluralize(helpers.number_with_delimiter(count.books), "book")
    (count.added.positive? && count.added < count.books) ? "#{books}, #{helpers.number_with_delimiter(count.added)} new" : books
  end
end
