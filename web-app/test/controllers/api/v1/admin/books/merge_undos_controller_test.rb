require "test_helper"

module Api
  module V1
    module Admin
      module Books
        class MergeUndosControllerTest < ActionDispatch::IntegrationTest
          setup do
            host! "dev-new.thegreatestbooks.org"
            @target = books_books(:war_and_peace)
            @source = books_books(:crime_and_punishment)
            ::Books::PurgeShowPagesJob.stubs(:perform_async)
            ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
            GenerateUserFavoritesListsJob.stubs(:perform_async)
            ::Services::RankingConfigurations::RequestRefresh.stubs(:call_for_ids)
            ::Services::RankingConfigurations::RequestRefresh.stubs(:call)
          end

          def json = response.parsed_body.deep_symbolize_keys

          def undo(body, token: ApiTokenSecrets::ADMIN)
            post "/api/v1/admin/books/merge_undos", params: body, as: :json, headers: bearer(token)
          end

          def merge_books!
            result = ::Books::Book::Merger.call(source: @source, target: @target)
            assert result.success?, result.errors.inspect
          end

          test "undoes a book merge" do
            merge_books!

            undo({item_type: "book", id: @source.id, note: "not the same book"})
            assert_api_response_conform(status: 200, api: :admin)

            assert ::Books::Book.exists?(@source.id)
            assert_equal @source.id, json[:data][:restored][:id]
            assert_equal @target.id, json[:data][:survivor][:id]
            assert_kind_of Array, json[:data][:report][:held_back]
            assert_equal false, json[:meta][:dry_run]
          end

          test "passes same_work to the service" do
            merge_books!
            ::Services::Books::UndoMerge.expects(:call)
              .with(item_type: "Books::Book", source_id: @source.id, note: "wrong way round", dry_run: false, same_work: true)
              .returns(::Services::Books::UndoMerge::Result.new(success?: false, data: {reason: :not_found}, errors: ["gone"]))

            undo({item_type: "book", id: @source.id, note: "wrong way round", same_work: true})

            assert_response :not_found
          end

          test "undoes an author merge" do
            source = books_authors(:bachman)
            target = books_authors(:king)
            assert ::Books::Author::Merger.call(source: source, target: target).success?

            undo({item_type: "author", id: source.id, note: "wrong author"})
            assert_api_response_conform(status: 200, api: :admin)

            assert ::Books::Author.exists?(source.id)
            assert_equal source.id, json[:data][:restored][:id]
          end

          test "dry run changes nothing" do
            merge_books!

            undo({item_type: "book", id: @source.id, note: "checking", dry_run: true})
            assert_api_response_conform(status: 200, api: :admin)

            assert_not ::Books::Book.exists?(@source.id)
            assert_nil json[:data][:restored]
            assert_equal true, json[:meta][:dry_run]
            assert ::Books::MergeSnapshot.live.exists?(source_id: @source.id)
          end

          test "404 for a merge with no snapshot" do
            undo({item_type: "book", id: 999_999_999, note: "nothing"})
            assert_api_response_conform(status: 404, api: :admin)
          end

          test "422 when the survivor is gone" do
            merge_books!
            ::Books::Book.find(@target.id).destroy!

            undo({item_type: "book", id: @source.id, note: "too late"})
            assert_api_response_conform(status: 422, api: :admin)

            assert_not ::Books::Book.exists?(@source.id)
          end

          test "422 when the source id is taken" do
            merge_books!
            ::Books::Book.insert!({id: @source.id, title: "Squatter", slug: "squatter-#{@source.id}", created_at: Time.current, updated_at: Time.current})

            undo({item_type: "book", id: @source.id, note: "taken"})
            assert_api_response_conform(status: 422, api: :admin)
          end

          test "400 without a note" do
            ::Services::Books::UndoMerge.expects(:call).never
            undo({item_type: "book", id: @source.id})
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "400 for a note over 1000 characters" do
            undo({item_type: "book", id: @source.id, note: "x" * 1001})
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "400 for an unknown item_type" do
            ::Services::Books::UndoMerge.expects(:call).never
            undo({item_type: "series", id: @source.id, note: "nope"})
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "400 for a bad id" do
            undo({item_type: "book", id: "abc", note: "nope"})
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "403 for a token without books:admin:merge" do
            merge_books!

            undo({item_type: "book", id: @source.id, note: "no"}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)

            assert_not ::Books::Book.exists?(@source.id)
          end

          test "403 when the user may not delete the survivor" do
            merge_books!
            ::Books::BookPolicy.any_instance.stubs(:destroy?).returns(false)

            undo({item_type: "book", id: @source.id, note: "no"})
            assert_api_response_conform(status: 403, api: :admin)

            assert_not ::Books::Book.exists?(@source.id)
          end
        end
      end
    end
  end
end
