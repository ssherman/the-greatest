class Books::SearchesController < ApplicationController
  ads_eligible only: [:index]

  include Cacheable

  layout "books/application"

  # A results page is keyed on visitor-supplied text: indexing it is unbounded
  # and caching it would hand one visitor's results to the next. `@indexable`
  # is left unset, which is what books_robots_content reads as noindex.
  before_action :prevent_caching

  def index
    @query = params[:q]
    @books = Books::BookSearchQuery.call(@query)
    # AdSense forbids ads on a screen without publisher content: the bare
    # search box and "No results found" carry none.
    @ads_eligible_page = false if @query.blank? || @books.blank?
  end
end
