require "test_helper"

module Services
  module Books
    class AdminMergeTest < ActiveSupport::TestCase
      setup do
        @source = books_books(:crime_and_punishment)
        @target = books_books(:war_and_peace)
      end

      def stub_merger(klass, stats)
        merger = stub(call: klass::Result.new(success?: true, data: nil, errors: []), stats: stats)
        klass.expects(:new).returns(merger)
      end

      test "a dry run calls no merger and has no warnings" do
        ::Books::Book::Merger.expects(:new).never

        result = AdminMerge.call(source: @source, target: @target, dry_run: true)

        assert result.success?
        assert_equal({warnings: []}, result.data)
        assert ::Books::Book.exists?(@source.id)
      end

      test "a dry run leaves no snapshot" do
        AdminMerge.call(source: @source, target: @target, dry_run: true)

        assert_equal 0, ::Books::MergeSnapshot.count
      end

      test "merging a record with itself fails" do
        ::Books::Book::Merger.expects(:new).never

        result = AdminMerge.call(source: @target, target: @target)

        assert_not result.success?
        assert_equal ["Cannot merge a record with itself"], result.errors
      end

      test "a real book merge deletes the source" do
        result = AdminMerge.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_not ::Books::Book.exists?(@source.id)
        assert ::Books::Book.exists?(@target.id)
      end

      test "a real author merge deletes the source" do
        source = books_authors(:king)
        target = books_authors(:tolstoy)

        result = AdminMerge.call(source: source, target: target)

        assert result.success?, result.errors.inspect
        assert_not ::Books::Author.exists?(source.id)
      end

      test "a merger failure carries the merger's errors" do
        merger = stub(call: ::Books::Book::Merger::Result.new(success?: false, data: nil, errors: ["boom"]), stats: {})
        ::Books::Book::Merger.expects(:new).returns(merger)

        result = AdminMerge.call(source: @source, target: @target)

        assert_not result.success?
        assert_equal ["boom"], result.errors
      end

      test "a post-commit error becomes a book warning" do
        stub_merger(::Books::Book::Merger, post_commit_error: "Redis down")

        result = AdminMerge.call(source: @source, target: @target)

        assert_equal [{code: "post_commit_error", detail: "Search reindexing, ranking recalculation and the generated favorites rebuild could not be scheduled (Redis down); they will need to be re-run."}],
          result.data[:warnings]
      end

      test "an author post-commit warning omits the favorites rebuild" do
        stub_merger(::Books::Author::Merger, post_commit_error: "Redis down")

        result = AdminMerge.call(source: books_authors(:king), target: books_authors(:tolstoy))

        assert_equal [{code: "post_commit_error", detail: "Search reindexing and ranking recalculation could not be scheduled (Redis down); they will need to be re-run."}],
          result.data[:warnings]
      end

      test "untransferred authors and credits become warnings naming each one" do
        stub_merger(::Books::Book::Merger,
          book_authors_not_transferred: 2,
          dropped_authors: [{id: 11, name: "Stephen King"}, {id: 12, name: "Peter Straub"}],
          credits_not_transferred: 1,
          dropped_credits: [{id: 13, name: "Constance Garnett", role: "translator"}])

        result = AdminMerge.call(source: @source, target: @target)

        assert_equal [
          {code: "book_authors_not_transferred",
           detail: "2 author(s) on the duplicate are not on the surviving book and did not transfer: Stephen King (author 11); Peter Straub (author 12). Each is either a duplicate author record (merge it into the survivor's author with merge_author) or a co-author missing from the survivor (add it with add_book_author)."},
          {code: "credits_not_transferred",
           detail: "1 credit(s) on the duplicate are not on the surviving book and did not transfer: Constance Garnett as translator (author 13). Each is either a duplicate author record (merge it with merge_author) or a credit missing from the survivor."}
        ], result.data[:warnings]
      end

      test "dropped identifier rejections become a warning listing each one" do
        dropped = [{family: "goodreads", value: "888", from_book_id: 5}]
        stub_merger(::Books::Book::Merger, identifier_rejections_dropped: dropped)

        result = AdminMerge.call(source: @source, target: @target)

        warning = result.data[:warnings].first
        assert_equal "identifier_rejections_dropped", warning[:code]
        assert_equal dropped, warning[:rejections]
        assert warning[:detail].present?
      end

      test "zero counts produce no warning" do
        stub_merger(::Books::Book::Merger, book_authors_not_transferred: 0, dropped_authors: [],
          credits_not_transferred: 0, dropped_credits: [])

        assert_equal [], AdminMerge.call(source: @source, target: @target).data[:warnings]
      end

      test "mismatched classes raise ArgumentError" do
        assert_raises(ArgumentError) { AdminMerge.call(source: @source, target: books_authors(:king)) }
      end
    end
  end
end
