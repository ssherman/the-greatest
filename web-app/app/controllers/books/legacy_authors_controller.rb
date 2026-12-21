class Books::LegacyAuthorsController < ApplicationController
  include Books::LegacyRecordLookup

  # find_legacy! looks ids up with find_by(id:), never find: Books::Author uses
  # friendly_id with :finders, which resolves slugs before primary keys.
  def show
    redirect_to author_path(legacy_author.slug), status: :moved_permanently
  end

  def all_books
    redirect_to author_all_books_path(legacy_author.slug), status: :moved_permanently
  end

  private

  def legacy_author
    find_legacy!(Books::Author, params[:id])
  end
end
