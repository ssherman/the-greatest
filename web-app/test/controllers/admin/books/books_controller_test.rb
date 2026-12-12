require "test_helper"

module Admin
  module Books
    class BooksControllerTest < ActionDispatch::IntegrationTest
      include BookSubmissionReviewHelper

      def user_added_submission
        stub_review_side_effects
        reviewable_submission
      end

      setup do
        @admin_user = users(:admin_user)
        @editor_user = users(:editor_user)
        @regular_user = users(:regular_user)
        @book = books_books(:war_and_peace)

        host! Rails.application.config.domains[:books]
      end

      # Authorization

      test "index redirects to root for unauthenticated users" do
        get admin_books_books_path
        assert_redirected_to books_root_path
      end

      test "index redirects to root for a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_books_path
        assert_redirected_to books_root_path
      end

      test "index allows an admin" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_books_path
        assert_response :success
      end

      test "index allows a books domain editor" do
        @regular_user.domain_roles.create!(domain: :books, permission_level: :editor)
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_books_path
        assert_response :success
      end

      # Index behavior

      test "index without a query renders the sorted list" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_books_path
        assert_response :success
      end

      test "index with a query loads books from OpenSearch in relevance order" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Search::Books::Search::BookGeneral.stubs(:call).returns([{id: @book.id.to_s, score: 1.0, source: {"title" => @book.title}}])
        get admin_books_books_path(q: "war")
        assert_response :success
      end

      test "index with a query that matches nothing does not error" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Search::Books::Search::BookGeneral.stubs(:call).returns([])
        get admin_books_books_path(q: "zzzznomatch")
        assert_response :success
      end

      test "index search includes collection books, not just standalone" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Search::Books::Search::BookGeneral.expects(:call).with("war", size: 1000, book_kind: nil, include_provisional: true).returns([])
        get admin_books_books_path(q: "war")
        assert_response :success
      end

      test "index tolerates a malicious sort param without raising" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_nothing_raised do
          get admin_books_books_path(sort: "'; DROP TABLE books_books; --")
        end
        assert_response :success
      end

      # Typeahead

      test "search returns autocomplete JSON" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Search::Books::Search::BookAutocomplete.expects(:call).with("war", size: 20, book_kind: nil, include_provisional: true).returns([{id: @book.id.to_s, score: 1.0, source: {"title" => @book.title}}])
        get search_admin_books_books_path(q: "war")
        assert_response :success
        body = JSON.parse(response.body)
        assert_equal @book.id, body.first["value"]
        assert_includes body.first["text"], @book.title
      end

      test "search for a submission's merge form leaves out provisional books and labels author and id" do
        sign_in_as(@admin_user, stub_auth: true)
        provisional = ::Books::Book.create!(title: "Provisional War", provisional: true)
        ::Search::Books::Search::BookAutocomplete.expects(:call).with("war", size: 20, book_kind: nil, include_provisional: false)
          .returns([{id: provisional.id.to_s, score: 1.0, source: {}}, {id: @book.id.to_s, score: 1.0, source: {}}])
        get search_admin_books_books_path(q: "war", public_only: "1")

        body = JSON.parse(response.body)
        assert_equal [@book.id], body.map { |entry| entry["value"] }
        assert_includes body.first["text"], "##{@book.id}"
        assert_includes body.first["text"], " by "
      end

      test "search returns an empty array when nothing matches" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Search::Books::Search::BookAutocomplete.stubs(:call).returns([])
        get search_admin_books_books_path(q: "zzz")
        assert_response :success
        assert_equal [], JSON.parse(response.body)
      end

      test "search omits the excluded book id" do
        sign_in_as(@admin_user, stub_auth: true)
        other = ::Books::Book.create!(title: "Other Book", book_kind: "standalone")
        ::Search::Books::Search::BookAutocomplete.stubs(:call).returns([{id: @book.id.to_s, score: 1.0, source: {}}, {id: other.id.to_s, score: 0.9, source: {}}])
        get search_admin_books_books_path(q: "book", exclude_id: @book.id)
        ids = JSON.parse(response.body).map { |r| r["value"] }
        assert_not_includes ids, @book.id
        assert_includes ids, other.id
      end

      # Show

      test "show renders for an admin" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_book_path(@book)
        assert_response :success
      end

      test "show badges a book a reader's request created, linking to its submissions" do
        row = user_added_submission
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_book_path(row.book)

        assert_select "[data-testid=user-added-badge][href=?]", admin_books_book_submissions_path(tab: "all", book_id: row.book_id), text: /User-added/
      end

      test "show does not badge a catalog book or one that absorbed a user-added duplicate" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_book_path(@book)
        assert_select "[data-testid=user-added-badge]", count: 0

        row = user_added_submission
        row.update_columns(book_id: @book.id, review_status: ::Books::BookSubmission.review_statuses[:merged])
        get admin_books_book_path(@book)
        assert_select "[data-testid=user-added-badge]", count: 0
      end

      test "show redirects a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        get admin_books_book_path(@book)
        assert_redirected_to books_root_path
      end

      # New / create

      test "new renders for a writer" do
        sign_in_as(@admin_user, stub_auth: true)
        get new_admin_books_book_path
        assert_response :success
      end

      test "create makes a book and redirects to it" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_difference("::Books::Book.count", 1) do
          post admin_books_books_path, params: {books_book: {title: "A Brand New Book", book_kind: "standalone", first_published_year: 1999}}
        end
        assert_redirected_to admin_books_book_path(::Books::Book.order(:created_at).last)
      end

      test "create writes admin rows for each title" do
        sign_in_as(@admin_user, stub_auth: true)
        post admin_books_books_path, params: {books_book: {title: "Alt Title Book", book_kind: "standalone", alternate_titles: ["", "First Alt", "Second Alt"]}}
        book = ::Books::Book.find_by(title: "Alt Title Book")
        assert_equal ["First Alt", "Second Alt"], book.reload.alternate_titles
        rows = AlternateTitle.where(titleable: book)
        assert_equal [["First Alt", "admin", "kept"], ["Second Alt", "admin", "kept"]], rows.order(:id).map { |r| [r.title, r.source, r.status] }
      end

      test "create with an invalid book writes no title rows" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_no_difference("AlternateTitle.count") do
          post admin_books_books_path, params: {books_book: {title: "", book_kind: "standalone", alternate_titles: ["X"]}}
        end
        assert_response :unprocessable_entity
      end

      test "create rejects an invalid book" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_no_difference("::Books::Book.count") do
          post admin_books_books_path, params: {books_book: {title: "", book_kind: "standalone"}}
        end
        assert_response :unprocessable_entity
      end

      test "create is forbidden for a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        assert_no_difference("::Books::Book.count") do
          post admin_books_books_path, params: {books_book: {title: "Nope", book_kind: "standalone"}}
        end
        assert_redirected_to books_root_path
      end

      # Edit / update / destroy

      test "edit renders for a writer" do
        sign_in_as(@admin_user, stub_auth: true)
        get edit_admin_books_book_path(@book)
        assert_response :success
      end

      test "update changes the book and redirects" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {title: "War and Peace (Revised)"}}
        assert_redirected_to admin_books_book_path(@book)
        assert_equal "War and Peace (Revised)", @book.reload.title
      end

      test "create refuses a bad page_range with 422 and writes nothing" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_no_difference "::Books::Book.count" do
          post admin_books_books_path, params: {books_book: {title: "Bad Range", page_range: "about 400", word_count: "-5"}}
        end
        assert_response :unprocessable_entity
      end

      test "create refuses a word_count past the column with 422, not a 500" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_no_difference "::Books::Book.count" do
          post admin_books_books_path, params: {books_book: {title: "Huge Count", word_count: "99999999999"}}
        end
        assert_response :unprocessable_entity
      end

      test "create saves a valid word_count and page_range and derives the length" do
        sign_in_as(@admin_user, stub_auth: true)
        post admin_books_books_path, params: {books_book: {title: "Length Book", word_count: "216000", page_range: "400"}}
        book = ::Books::Book.find_by!(title: "Length Book")
        assert_redirected_to admin_books_book_path(book)
        assert_equal [216_000, "400", "moderate"], [book.word_count, book.page_range, book.book_length]
      end

      test "create stores a blank page_range as nil" do
        sign_in_as(@admin_user, stub_auth: true)
        post admin_books_books_path, params: {books_book: {title: "Blank Range", page_range: "", word_count: ""}}
        book = ::Books::Book.find_by!(title: "Blank Range")
        assert_nil book.page_range
        assert_nil book.word_count
      end

      test "update saves word_count and page_range from the form" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {word_count: "216000", page_range: "400"}}
        assert_redirected_to admin_books_book_path(@book)
        assert_equal [216_000, "400"], [@book.reload.word_count, @book.page_range]
      end

      test "update re-renders with 422 for a bad page_range" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {page_range: "about 400"}}
        assert_response :unprocessable_entity
      end

      test "a 422 for a bad page_range leaves the title and page_range unchanged" do
        sign_in_as(@admin_user, stub_auth: true)
        @book.update!(page_range: "300")
        original_title = @book.title
        patch admin_books_book_path(@book), params: {books_book: {title: "New Title", page_range: "about 400"}}
        assert_response :unprocessable_entity
        assert_equal [original_title, "300"], [@book.reload.title, @book.page_range]
      end

      test "emptying word_count in the form records a cleared field" do
        sign_in_as(@admin_user, stub_auth: true)
        @book.update!(word_count: 286_000)
        patch admin_books_book_path(@book), params: {books_book: {word_count: ""}}
        assert_nil @book.reload.word_count
        assert @book.cleared_fields.exists?(field_name: "word_count")
      end

      test "update blanking the year writes an admin_ui cleared row" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {title: @book.title, first_published_year: ""}}
        assert_nil @book.reload.first_published_year
        row = @book.cleared_fields.find_by!(field_name: "first_published_year")
        assert_equal ["admin_ui", @admin_user], [row.cleared_via, row.cleared_by]
      end

      test "update leaving an already-blank year blank writes no cleared row" do
        sign_in_as(@admin_user, stub_auth: true)
        @book.update!(first_published_year: nil)
        patch admin_books_book_path(@book), params: {books_book: {title: @book.title, first_published_year: ""}}
        assert_equal 0, @book.cleared_fields.count
      end

      test "update keeps a comma title whole" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {title: @book.title, alternate_titles: ["", "Good Night, Mr. Tom"]}}
        rows = AlternateTitle.where(titleable: @book, status: :kept)
        assert_equal [["Good Night, Mr. Tom", "admin"]], rows.map { |r| [r.title, r.source] }
        assert_nil AlternateTitle.find_by(titleable: @book, title: "Good Night")
        assert_equal ["Good Night, Mr. Tom"], @book.reload.alternate_titles
      end

      test "update marks a dropped title removed" do
        Services::AlternateTitles::Writer.replace(record: @book, titles: ["A", "B"], source: :admin, user: @admin_user)
        @book.save!
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {title: @book.title, alternate_titles: ["", "A"]}}
        b = AlternateTitle.find_by!(titleable: @book, title: "B")
        assert b.removed?
        assert b.decided_by_admin?
        assert_equal @admin_user.id, b.decided_by_user_id
        assert_equal ["A"], @book.reload.alternate_titles
      end

      test "update clears every title when only the blank is submitted" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {title: @book.title, alternate_titles: [""]}}
        assert_equal [], @book.reload.alternate_titles
        assert AlternateTitle.where(titleable: @book).all?(&:removed?)
      end

      test "update without the key changes no titles" do
        before = AlternateTitle.where(titleable: @book).order(:id).pluck(:id, :title, :status)
        copy = @book.alternate_titles
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {title: @book.title}}
        assert_equal [before, copy], [AlternateTitle.where(titleable: @book).order(:id).pluck(:id, :title, :status), @book.reload.alternate_titles]
      end

      test "update that fails validation writes no rows" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_no_difference("AlternateTitle.count") do
          patch admin_books_book_path(@book), params: {books_book: {title: "", alternate_titles: ["Brand New"]}}
        end
        assert_response :unprocessable_entity
      end

      test "update rejects invalid data" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_book_path(@book), params: {books_book: {title: ""}}
        assert_response :unprocessable_entity
        assert @book.reload.title.present?
      end

      test "destroy deletes the book" do
        book = ::Books::Book.create!(title: "Disposable", book_kind: "standalone")
        sign_in_as(@admin_user, stub_auth: true)
        assert_difference("::Books::Book.count", -1) do
          delete admin_books_book_path(book)
        end
        assert_redirected_to admin_books_books_path
      end

      test "destroy purges every cached page of public goals that counted the book" do
        completed_on = Date.new(2026, 8, 29)
        goal = ::Books::ReadingGoal.create!(
          user: @regular_user,
          name: "Deletion goal",
          target_count: 12,
          starts_on: completed_on,
          ends_on: completed_on,
          public: true
        )
        read_list = user_lists(:regular_user_books_read)
        book = ::Books::Book.create!(title: "Counted book", book_kind: "standalone")
        read_list.user_list_items.create!(listable: book, completed_on: completed_on)
        24.times do |index|
          counted_book = ::Books::Book.create!(title: "Goal page book #{index}", book_kind: "standalone")
          read_list.user_list_items.create!(listable: counted_book, completed_on: completed_on)
        end
        expected_urls = [
          "https://#{Rails.application.config.domains[:books]}/reading_goals/#{goal.id}",
          "https://#{Rails.application.config.domains[:books]}/reading_goals/#{goal.id}/page/2"
        ]
        ::Books::ReadingGoals::PurgeCachedPagesJob.clear
        sign_in_as(@admin_user, stub_auth: true)

        Sidekiq::Testing.fake! do
          delete admin_books_book_path(book)

          assert_equal [["books", expected_urls]],
            ::Books::ReadingGoals::PurgeCachedPagesJob.jobs.map { |job| job.fetch("args") }
        end
      end

      test "destroy does not enqueue a goal purge before its transaction commits" do
        completed_on = Date.new(2026, 8, 29)
        book = ::Books::Book.create!(title: "Rollback counted book", book_kind: "standalone")
        user_lists(:regular_user_books_read).user_list_items.create!(listable: book, completed_on: completed_on)
        ::Books::ReadingGoal.create!(
          user: @regular_user,
          name: "Rollback deletion goal",
          target_count: 12,
          starts_on: completed_on,
          ends_on: completed_on,
          public: true
        )
        ::Books::ReadingGoals::PurgeCachedPagesJob.clear
        sign_in_as(@admin_user, stub_auth: true)

        Sidekiq::Testing.fake! do
          ::Books::Book.transaction(requires_new: true) do
            delete admin_books_book_path(book)

            assert_empty ::Books::ReadingGoals::PurgeCachedPagesJob.jobs
            raise ActiveRecord::Rollback
          end

          assert_empty ::Books::ReadingGoals::PurgeCachedPagesJob.jobs
          assert ::Books::Book.exists?(book.id)
        end
      end

      test "destroy is forbidden for a regular user" do
        sign_in_as(@regular_user, stub_auth: true)
        assert_no_difference("::Books::Book.count") do
          delete admin_books_book_path(@book)
        end
        assert_redirected_to books_root_path
      end

      # Images

      test "the book images index frame renders for the book" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_book_images_path(@book)
        assert_response :success
      end

      test "uploading an image attaches it to the book via the shared images controller" do
        sign_in_as(@admin_user, stub_auth: true)
        assert_difference("Image.count", 1) do
          post admin_books_book_images_path(@book), params: {
            image: {
              file: fixture_file_upload("test_image.png", "image/png"),
              notes: "Cover",
              primary: true
            }
          }
        end
        assert_includes @book.reload.images.map(&:id), Image.order(:created_at).last.id
      end

      # execute_action / merge

      test "an admin can merge a book via execute_action" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        sign_in_as(@admin_user, stub_auth: true)
        target = books_books(:war_and_peace)
        source = books_books(:crime_and_punishment)

        post execute_action_admin_books_book_path(target), params: {
          action_name: "MergeBook",
          source_book_id: source.id.to_s,
          confirm_merge: "1"
        }

        assert_redirected_to admin_books_book_path(target)
        assert_not ::Books::Book.exists?(source.id)
      end

      test "merge via turbo_stream replaces the flash target and still performs the merge" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        sign_in_as(@admin_user, stub_auth: true)
        target = books_books(:war_and_peace)
        source = books_books(:crime_and_punishment)

        post execute_action_admin_books_book_path(target), params: {
          action_name: "MergeBook",
          source_book_id: source.id.to_s,
          confirm_merge: "1"
        }, as: :turbo_stream

        assert_response :success
        assert_match(/turbo-stream/, response.content_type)
        assert_includes response.body, 'target="flash"'
        assert_not ::Books::Book.exists?(source.id)
      end

      # This is the entire point of the destructive? gate, and it is invisible if
      # only the happy path is covered.
      test "a books domain editor cannot merge" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        @regular_user.domain_roles.create!(domain: :books, permission_level: :editor)
        sign_in_as(@regular_user, stub_auth: true)
        target = books_books(:war_and_peace)
        source = books_books(:crime_and_punishment)

        post execute_action_admin_books_book_path(target), params: {
          action_name: "MergeBook",
          source_book_id: source.id.to_s,
          confirm_merge: "1"
        }

        assert_redirected_to books_root_path
        assert ::Books::Book.exists?(source.id), "an editor must not be able to delete via merge"
      end

      test "a books domain moderator can merge" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        @regular_user.domain_roles.create!(domain: :books, permission_level: :moderator)
        sign_in_as(@regular_user, stub_auth: true)
        target = books_books(:war_and_peace)
        source = books_books(:crime_and_punishment)

        post execute_action_admin_books_book_path(target), params: {
          action_name: "MergeBook",
          source_book_id: source.id.to_s,
          confirm_merge: "1"
        }

        assert_not ::Books::Book.exists?(source.id)
      end

      # execute_action / enrich

      test "an admin can queue enrichment via execute_action" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Books::EnrichBookJob.expects(:perform_async).with(@book.id, false)

        post execute_action_admin_books_book_path(@book), params: {action_name: "EnrichBook"}

        assert_redirected_to admin_books_book_path(@book)
      end

      test "the force_research checkbox queues a web search run" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Books::EnrichBookJob.expects(:perform_async).with(@book.id, true)

        post execute_action_admin_books_book_path(@book), params: {action_name: "EnrichBook", force_research: "1"}, as: :turbo_stream

        assert_response :success
        assert_includes response.body, 'target="flash"'
      end

      test "an unchecked force_research box is a knowledge run" do
        sign_in_as(@admin_user, stub_auth: true)
        ::Books::EnrichBookJob.expects(:perform_async).with(@book.id, false)

        post execute_action_admin_books_book_path(@book), params: {action_name: "EnrichBook", force_research: "0"}

        assert_redirected_to admin_books_book_path(@book)
      end

      # Enrichment is not destructive, so write access is enough.
      test "a books domain editor can queue enrichment" do
        @regular_user.domain_roles.create!(domain: :books, permission_level: :editor)
        sign_in_as(@regular_user, stub_auth: true)
        ::Books::EnrichBookJob.expects(:perform_async).with(@book.id, false)

        post execute_action_admin_books_book_path(@book), params: {action_name: "EnrichBook"}

        assert_redirected_to admin_books_book_path(@book)
      end

      # EnrichBook is gated by BookPolicy#execute_action? alone (no destroy?
      # gate, since it is non-destructive) -- and a force_research run spends
      # real money. A viewer (read-only) must still be refused.
      test "a books domain viewer cannot queue enrichment" do
        @regular_user.domain_roles.create!(domain: :books, permission_level: :viewer)
        sign_in_as(@regular_user, stub_auth: true)
        ::Books::EnrichBookJob.expects(:perform_async).never

        post execute_action_admin_books_book_path(@book), params: {action_name: "EnrichBook"}

        assert_redirected_to books_root_path
      end

      test "execute_action rejects an action name outside the allowlist" do
        sign_in_as(@admin_user, stub_auth: true)

        post execute_action_admin_books_book_path(books_books(:war_and_peace)),
          params: {action_name: "Object"}

        assert_response :bad_request
      end
    end
  end
end
