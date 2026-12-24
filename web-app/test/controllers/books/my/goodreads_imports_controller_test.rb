require "test_helper"

class Books::My::GoodreadsImportsControllerTest < ActionDispatch::IntegrationTest
  include GoodreadsImportHelper

  setup do
    host! Rails.application.config.domains[:books]
    @user = User.create!(email: "member-import@example.com", role: :user, email_verified: false)
    @import = @user.goodreads_imports.create!(status: :complete, rows_count: 1)
    @import.rows.create!(row_number: 1, raw: {"Title" => "War and Peace", "Author" => "Leo Tolstoy"}, outcome: :failed, error: "x")
  end

  def upload
    bytes = goodreads_csv({"Book Id" => "656", "Title" => "War and Peace", "Author" => "Leo Tolstoy", "Exclusive Shelf" => "read"})
    Rack::Test::UploadedFile.new(StringIO.new(bytes), "text/csv", original_filename: "export.csv")
  end

  test "every action needs a signed-in user" do
    get books_my_goodreads_imports_path
    assert_response :redirect
    post books_my_goodreads_imports_path, params: {goodreads_import: {file: upload}}
    assert_response :redirect
    get books_my_goodreads_import_path(@import)
    assert_response :redirect
  end

  test "index lists only the member's own member imports and is not cached" do
    other = users(:regular_user).goodreads_imports.create!(status: :complete)
    @user.goodreads_imports.create!(status: :complete, source: :legacy_replay, legacy_import_id: 8101)
    sign_in_as(@user, stub_auth: true)

    get books_my_goodreads_imports_path

    assert_response :success
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_equal [@import.id], @controller.view_assigns.fetch("imports").map(&:id)
    assert_not_includes @controller.view_assigns.fetch("imports").map(&:id), other.id
  end

  test "create starts an import and redirects to its summary" do
    ::Books::Goodreads::RunImportJob.stubs(:perform_async)
    sign_in_as(@user, stub_auth: true)

    assert_difference -> { @user.goodreads_imports.count }, 1 do
      post books_my_goodreads_imports_path, params: {goodreads_import: {file: upload}}
    end

    assert_redirected_to books_my_goodreads_import_path(@user.goodreads_imports.order(:id).last)
  end

  test "create keeps the email box as it was left" do
    ::Books::Goodreads::RunImportJob.stubs(:perform_async)
    sign_in_as(@user, stub_auth: true)

    post books_my_goodreads_imports_path, params: {goodreads_import: {file: upload, email_when_done: "1"}}
    ticked = @user.goodreads_imports.order(:id).last
    ticked.update!(status: :complete)
    post books_my_goodreads_imports_path, params: {goodreads_import: {file: upload, email_when_done: "0"}}

    assert_equal [true, false], [ticked.email_when_done, @user.goodreads_imports.order(:id).last.email_when_done]
  end

  test "the upload page works while an import runs, and for a member with no email" do
    sign_in_as(@user, stub_auth: true)
    @import.update!(status: :resolving, total_rows: 3)
    get books_my_goodreads_imports_path
    assert_response :success
    assert_select "input[type=file]", 0

    @import.update!(status: :complete)
    User.any_instance.stubs(:email).returns(nil)
    get books_my_goodreads_imports_path
    assert_response :success
    assert_select "input[type=file]", 1
    assert_select "input[type=checkbox][name='goodreads_import[email_when_done]']", 0
  end

  test "a refused upload re-renders the page as unprocessable" do
    sign_in_as(@user, stub_auth: true)

    assert_no_difference -> { ::Books::GoodreadsImport.count } do
      post books_my_goodreads_imports_path, params: {goodreads_import: {file: nil}}
    end

    assert_response :unprocessable_entity
    assert_not_empty @controller.view_assigns.fetch("errors")
  end

  test "an export with no usable row is refused before an import exists" do
    sign_in_as(@user, stub_auth: true)
    bytes = goodreads_csv({"Title" => "Emma", "Author" => "Jane Austen", "Exclusive Shelf" => "read"})
    file = Rack::Test::UploadedFile.new(StringIO.new(bytes), "text/csv", original_filename: "export.csv")

    assert_no_difference -> { ::Books::GoodreadsImport.count } do
      post books_my_goodreads_imports_path, params: {goodreads_import: {file: file}}
    end

    assert_response :unprocessable_entity
    assert_not_empty @controller.view_assigns.fetch("errors")
  end

  test "show is the member's own import; another member's is a 404" do
    sign_in_as(@user, stub_auth: true)
    get books_my_goodreads_import_path(@import)
    assert_response :success

    other = users(:regular_user).goodreads_imports.create!(status: :complete)
    get books_my_goodreads_import_path(other)
    assert_response :not_found
  end

  def finished_import(books)
    @import.rows.destroy_all
    books.each_with_index do |book, index|
      edition = goodreads_edition(title: "Finished #{index}", book: book, resolution: :matched, resolved_at: Time.current)
      @import.rows.create!(row_number: index + 1, goodreads_edition: edition, outcome: :applied, exclusive_shelf: "read", rating: 4)
    end
    @import.rows.create!(row_number: books.size + 1, outcome: :parked, raw: {"Title" => "Nowhere"})
    sign_in_as(@user, stub_auth: true)
  end

  test "a finished import shows its totals, lists, books and what could not be added" do
    finished_import([books_books(:war_and_peace), books_books(:got)])

    get books_my_goodreads_import_path(@import)

    assert_response :success
    assert_equal [books_books(:war_and_peace), books_books(:got)], @controller.view_assigns.fetch("books").to_a
    assert_select "a[href=?]", book_path(books_books(:got).slug)
    assert_select "a[href=?]", my_list_path(::Books::UserList.find_by!(user: @user, list_type: :read))
    assert_select "[data-testid=import-missing]:not([open])", 1
    assert_select "a[href*=corrections]", 0
  end

  test "the books of a big import are paged, and a page past the end is a 404" do
    finished_import((1..101).map { |n| Books::Book.create!(title: "Paged #{n}") })

    get books_my_goodreads_import_page_path(@import, page: 2)
    assert_response :success
    assert_equal ["Paged 101"], @controller.view_assigns.fetch("books").map(&:title)
    assert_select "[data-testid=import-totals]", 0
    assert_select "a[href=?]", books_my_goodreads_import_path(@import)

    get books_my_goodreads_import_page_path(@import, page: 3)
    assert_response :not_found
  end

  test "more books cost no more queries" do
    finished_import((1..30).map { |n| Books::Book.create!(title: "Counted #{n}") })
    few = @user.goodreads_imports.create!(status: :complete)
    @import.rows.where(row_number: 1..3).each { |row| few.rows.create!(row.attributes.except("id", "import_id")) }
    get books_my_goodreads_import_path(few) # warm what the first request loads once

    small, large = [few, @import].map do |import|
      count = 0
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| count += 1 unless payload[:name] == "SCHEMA" } # cached ones too: they are still asked for
      get books_my_goodreads_import_path(import)
      ActiveSupport::Notifications.unsubscribe(subscriber)
      count
    end
    assert_operator large - small, :<=, 2
  end

  test "an import nothing came of opens the list of what could not be added" do
    finished_import([])

    get books_my_goodreads_import_path(@import)

    assert_response :success
    assert_select "[data-testid=import-totals]", 0
    assert_select "[data-testid=import-missing][open]", 1
  end

  def running_import
    @import.update!(status: :resolving, total_rows: 4)
    edition = goodreads_edition(title: "Progress Book", book: books_books(:war_and_peace), resolution: :matched, resolved_at: Time.current)
    @import.rows.create!(row_number: 2, goodreads_edition: edition, outcome: :applied)
    @import.rows.create!(row_number: 3)
    sign_in_as(@user, stub_auth: true)
  end

  test "the page of a running import works, with and without an email address" do
    running_import
    get books_my_goodreads_import_path(@import)
    assert_response :success
    assert_nil response.headers["Refresh"]
    assert_select "[data-controller='books--goodreads-import-progress']", 1
    assert_select "main input[type=checkbox][name=email_when_done]", 1

    User.any_instance.stubs(:email).returns(nil)
    get books_my_goodreads_import_path(@import)
    assert_response :success
    assert_select "main input[type=checkbox][name=email_when_done]", 0
  end

  test "progress says how far a running import is, with its newest books" do
    running_import

    get progress_books_my_goodreads_import_path(@import), as: :json

    body = response.parsed_body
    assert_equal [false, 2, 4, 50, books_books(:war_and_peace).id.to_s], body.values_at("finished", "done", "total", "percent", "books_key")
    assert_includes body["books_html"], books_books(:war_and_peace).title
    assert_predicate body["note"], :present?
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
  end

  test "progress leaves the books out when the page already has them" do
    running_import

    get progress_books_my_goodreads_import_path(@import, books_key: books_books(:war_and_peace).id), as: :json

    assert_nil response.parsed_body["books_html"]
  end

  test "progress says when there is nothing more to wait for" do
    sign_in_as(@user, stub_auth: true)
    [{status: :complete}, {status: :failed}, {status: :failed, review_status: :rejected}].each do |state|
      @import.update!(review_status: :pending, **state)
      get progress_books_my_goodreads_import_path(@import), as: :json
      assert_equal true, response.parsed_body["finished"], state.inspect
    end
  end

  test "progress and the email box answer only the import's own signed-in member" do
    get progress_books_my_goodreads_import_path(@import), as: :json
    assert_response :unauthorized
    patch books_my_goodreads_import_path(@import), params: {email_when_done: true}, as: :json
    assert_response :unauthorized

    sign_in_as(@user, stub_auth: true)
    other = users(:regular_user).goodreads_imports.create!(status: :resolving)
    get progress_books_my_goodreads_import_path(other), as: :json
    assert_response :not_found
    patch books_my_goodreads_import_path(other), params: {email_when_done: true}, as: :json
    assert_response :not_found
    assert_not other.reload.email_when_done
  end

  test "the email box is saved while the import runs" do
    running_import

    [true, false].each do |ticked|
      patch books_my_goodreads_import_path(@import), params: {email_when_done: ticked}, as: :json
      assert_response :no_content
      assert_equal ticked, @import.reload.email_when_done
    end
  end

  test "there is no email box for an import that sent its email, or that the member did not upload" do
    running_import
    [{emailed_at: Time.current}, {emailed_at: nil, finishes_legacy_import_id: 8200}].each do |state|
      @import.update!(state)
      get books_my_goodreads_import_path(@import)
      assert_select "main input[type=checkbox][name=email_when_done]", 0
      patch books_my_goodreads_import_path(@import), params: {email_when_done: true}, as: :json
      assert_response :unprocessable_entity
    end
  end

  test "the pages of an import ask the browser to look again at which lists the books are on" do
    finished_import([books_books(:war_and_peace)])
    get books_my_goodreads_import_path(@import)

    assert_predicate response.cookies["tg_state_mark"], :present?
    assert_select "meta[name=tg-page-request]", 0
  end

  test "the email box is refused once the import is over, or with no address" do
    sign_in_as(@user, stub_auth: true)
    patch books_my_goodreads_import_path(@import), params: {email_when_done: true}, as: :json
    assert_response :unprocessable_entity

    @import.update!(status: :resolving)
    User.any_instance.stubs(:email).returns(nil)
    patch books_my_goodreads_import_path(@import), params: {email_when_done: true}, as: :json
    assert_response :unprocessable_entity
    assert_not @import.reload.email_when_done
  end

  test "a stopped import says so and still shows what it added; a rejected one shows nothing" do
    finished_import([books_books(:war_and_peace)])
    @import.update!(status: :failed, error: "boom")
    get books_my_goodreads_import_path(@import)
    assert_response :success
    assert_select "[data-testid=import-stopped]", 1
    assert_select "[data-testid=import-totals]", 1

    @import.update!(review_status: :rejected, reviewed_at: Time.current)
    get books_my_goodreads_import_path(@import)
    assert_response :success
    assert_select "[data-testid=import-stopped], [data-testid=import-totals], [data-testid=import-missing]", 0
  end
end
