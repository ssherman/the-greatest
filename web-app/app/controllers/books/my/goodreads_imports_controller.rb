# The member's Goodreads import pages: the upload, and one page per import that
# shows how far it is while it runs and what it brought once it is over.
class Books::My::GoodreadsImportsController < ApplicationController
  include Cacheable
  include Pagy::Method
  include PathBasedPagination
  include UserStateChangeMarker

  BOOKS_PER_PAGE = 100

  layout "books/application"

  before_action :prevent_caching
  before_action :require_signed_in!
  before_action :set_import, only: [:show, :progress, :update]

  def index
    @imports = imports
  end

  def create
    @email_when_done = params.dig(:goodreads_import, :email_when_done) == "1"
    result = Services::Books::GoodreadsImports::StartImport.call(user: current_user, upload: params.dig(:goodreads_import, :file),
      email_when_done: @email_when_done)
    if result.success?
      redirect_to books_my_goodreads_import_path(result.data[:import]), status: :see_other
    else
      @errors = result.errors
      @imports = imports
      render :index, status: :unprocessable_entity
    end
  end

  def show
    # The import writes to the member's lists from a job, which cannot tell
    # their browser: its copy of "which lists is this book on" is stale.
    mark_user_state_changed
    case @import.reader_status
    when :importing
      @progress = Services::Books::GoodreadsImports::ImportProgress.new(@import)
      @books = @progress.newest_books
    when :finished, :stopped
      @summary = Services::Books::GoodreadsImports::ImportSummary.new(@import)
      @pagy, @books = pagy_path(@summary.books, limit: BOOKS_PER_PAGE)
    end
  end

  # What the progress page asks every few seconds. The books come along only
  # when they are not the ones the page already shows.
  def progress
    return render json: {finished: true} unless @import.in_progress?

    progress = Services::Books::GoodreadsImports::ImportProgress.new(@import)
    books = progress.newest_books
    key = books.map(&:id).join(",")
    changed = key != params[:books_key].to_s
    mark_user_state_changed if changed
    render json: {
      finished: false, done: progress.done, total: progress.total, percent: progress.percent, note: progress.note, books_key: key,
      books_html: (render_to_string(partial: "newest_books", formats: [:html], locals: {books: books}) if changed)
    }
  end

  # The email box, on the progress page.
  def update
    return head :unprocessable_entity unless @import.in_progress? && @import.reader_email_offered?

    # Not update!: the recovery sweep reads updated_at as the sign of life of
    # the import's run.
    @import.update_columns(email_when_done: ActiveModel::Type::Boolean.new.cast(params[:email_when_done]) || false)
    head :no_content
  end

  private

  def imports
    current_user.goodreads_imports.member.order(created_at: :desc)
  end

  def set_import
    @import = imports.find(params[:id])
  end
end
