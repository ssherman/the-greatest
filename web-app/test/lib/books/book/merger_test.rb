require "test_helper"

module Books
  class Book
    class MergerTest < ActiveSupport::TestCase
      def reject_on(book, family, value)
        ::Books::IdentifierRejection.create!(book: book, family: family, value: value, note: "wrong",
          rejected_by: users(:admin_user), removed_rows: [])
      end

      def setup
        @source = books_books(:crime_and_punishment)
        @target = books_books(:war_and_peace)
        ::Books::PurgeShowPagesJob.stubs(:perform_async)
        ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
      end

      test "a merge records a snapshot" do
        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        snapshot = ::Books::MergeSnapshot.live.sole
        assert_equal ["Books::Book", @source.id, @target.id], [snapshot.item_type, snapshot.source_id, snapshot.target_id]
        assert_equal [@source.id, @target.id].sort, snapshot.before["books_books"].map { |row| row["id"] }
        assert_equal [@target.id], snapshot.after["books_books"].map { |row| row["id"] }
      end

      test "the merger exposes the snapshot it wrote" do
        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        assert_equal ::Books::MergeSnapshot.live.sole, merger.snapshot
      end

      test "a copied category item is listed as added" do
        category = ::Books::Category.create!(name: "Russian Realism", category_type: :subject)
        CategoryItem.create!(category: category, item: @source)

        ::Books::Book::Merger.call(source: @source, target: @target)

        copied = CategoryItem.find_by!(category_id: category.id, item: @target)
        assert_includes ::Books::MergeSnapshot.live.sole.added["category_items"], copied.id
      end

      test "a row outside the survivor scopes is in after, pointing at the target, and not added" do
        user_list = user_lists(:regular_user_books_favorites)
        user_list_items(:regular_user_books_item_1).destroy!
        entry = UserListItem.create!(user_list: user_list, listable: @source, position: 5)

        ::Books::Book::Merger.call(source: @source, target: @target)

        snapshot = ::Books::MergeSnapshot.live.sole
        row = snapshot.after["user_list_items"].find { |r| r["id"] == entry.id }
        assert_equal @target.id, row["listable_id"]
        assert_not_includes Array(snapshot.added["user_list_items"]), entry.id
      end

      test "a snapshot that cannot be written rolls the merge back" do
        ::Books::MergeSnapshot.stubs(:create!).raises(ActiveRecord::RecordInvalid)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not result.success?
        assert ::Books::Book.exists?(@source.id)
      end

      test "a failed precondition leaves no snapshot" do
        result = ::Books::Book::Merger.call(source: @source, target: @target, precondition: ->(_s, _t) { "not now" })

        assert_not result.success?
        assert_equal 0, ::Books::MergeSnapshot.count
      end

      test "a merge that raises before commit leaves no snapshot" do
        ::Books::Book::Merger.any_instance.stubs(:merge_reviews).raises("boom")

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not result.success?
        assert_equal 0, ::Books::MergeSnapshot.count
      end

      test "the source's rejections move to the survivor" do
        rejection = reject_on(@source, "goodreads", "777")

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal @target.id, rejection.reload.book_id
      end

      test "a survivor rejection of a value the source's edition holds is dropped and reported, and the merge succeeds" do
        reject_on(@target, "goodreads", "888")
        edition = ::Books::Edition.create!(book: @source, title: "Ed")
        edition.identifiers.create!(identifier_type: :books_edition_goodreads_id, value: "888")

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, result.errors.inspect
        assert_equal [{family: "goodreads", value: "888", from_book_id: @target.id}], merger.stats[:identifier_rejections_dropped]
        assert_equal 0, ::Books::IdentifierRejection.where(book_id: @target.id).count
      end

      test "a source rejection of a value the survivor holds is dropped and reported" do
        reject_on(@source, "goodreads", "999")
        @target.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "999")

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, result.errors.inspect
        assert_equal [{family: "goodreads", value: "999", from_book_id: @source.id}], merger.stats[:identifier_rejections_dropped]
        assert_equal 0, ::Books::IdentifierRejection.where(family: "goodreads", value: "999").count
        assert_equal 0, merger.stats[:identifier_rejections_moved]
      end

      test "a key rejected on both books keeps the survivor's row" do
        kept = reject_on(@target, "goodreads", "555")
        reject_on(@source, "goodreads", "555")

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        assert merger.call.success?

        assert_equal [kept.id], ::Books::IdentifierRejection.where(family: "goodreads", value: "555").pluck(:id)
        assert_equal 0, merger.stats[:identifier_rejections_moved]
        assert_empty merger.stats[:identifier_rejections_dropped]
      end

      def removed_row(holder, value, type: "books_work_goodreads_id")
        {"holder_type" => holder.class.name, "holder_id" => holder.id, "identifier_type" => type, "value" => value, "source" => "legacy"}
      end

      test "a moved rejection's book-level removed rows point at the survivor, so Restore puts them back there" do
        edition = ::Books::Edition.create!(book: @source, title: "Ed")
        rejection = reject_on(@source, "goodreads", "777")
        rejection.update!(removed_rows: [removed_row(@source, "777"),
          removed_row(edition, "777", type: "books_edition_goodreads_id")])

        assert ::Books::Book::Merger.call(source: @source, target: @target).success?

        rows = rejection.reload.removed_rows
        assert_equal [["Books::Book", @target.id], ["Books::Edition", edition.id]], rows.map { [it["holder_type"], it["holder_id"]] }

        result = ::Services::Books::IdentifierRejections::Restore.call(rejection: rejection)
        assert_empty result.data[:skipped]
        assert @target.identifiers.exists?(identifier_type: "books_work_goodreads_id", value: "777")
        assert edition.identifiers.exists?(identifier_type: "books_edition_goodreads_id", value: "777")
      end

      test "a key rejected on both books keeps both books' removed rows and notes on the survivor's rejection" do
        kept = reject_on(@target, "goodreads", "555")
        kept.update!(note: "target note", removed_rows: [removed_row(@target, "555")])
        gone = reject_on(@source, "goodreads", "555")
        gone.update!(note: "source note", removed_rows: [removed_row(@source, "555 ")])

        assert ::Books::Book::Merger.call(source: @source, target: @target).success?

        kept.reload
        assert_equal [["Books::Book", @target.id, "555"], ["Books::Book", @target.id, "555 "]],
          kept.removed_rows.map { [it["holder_type"], it["holder_id"], it["value"]] }
        assert_includes kept.note, "target note"
        assert_includes kept.note, "source note"
      end

      test "each dropped rejection is logged, whoever reads the stats" do
        reject_on(@source, "goodreads", "999")
        @target.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "999")
        Rails.logger.stubs(:info)
        Rails.logger.expects(:info)
          .with("event=identifier_rejection_dropped book_id=#{@source.id} family=goodreads value=999 merged_into=#{@target.id}").once

        assert ::Books::Book::Merger.call(source: @source, target: @target).success?
      end

      test "the merged-away book's verification, findings and candidates go; the target's stay" do
        source_row = ::Books::Verification.create!(book: @source, work_outcome: :keyed, run_id: "r")
        target_row = ::Books::Verification.create!(book: @target, work_outcome: :keyed, run_id: "r")
        ::Books::VerificationFinding.create!(verification: source_row, book: @source, kind: :added, identifier_type: :books_work_isbn13, value: "1")
        pointing = ::Books::VerificationFinding.create!(verification: target_row, book: @target, kind: :also_held,
          identifier_type: :books_work_isbn13, value: "2", other_book_id: @source.id)
        kept = ::Books::VerificationFinding.create!(verification: target_row, book: @target, kind: :added, identifier_type: :books_work_isbn13, value: "3")
        ::Books::EditionCandidate.create!(book: @source, edition_key: "OL1M")

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not ::Books::Verification.exists?(source_row.id)
        assert_not ::Books::VerificationFinding.exists?(pointing.id)
        assert ::Books::VerificationFinding.exists?(kept.id)
        assert_equal 0, ::Books::EditionCandidate.where(book_id: @source.id).count
      end

      test "buy links: stores the target lacks move over, the target's own rows stay" do
        BuyLink.create!(purchasable: @source, store: :amazon, code: "SRC", status: :available)
        source_shop = BuyLink.create!(purchasable: @source, store: :bookshop_org, code: "9780000000002", status: :available)
        target_amazon = BuyLink.create!(purchasable: @target, store: :amazon, code: "TGT", status: :available)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        links = BuyLink.where(purchasable_type: "Books::Book", purchasable_id: @target.id)
        assert_equal 2, links.count
        assert_equal target_amazon.id, links.find_by(store: :amazon).id
        assert_equal source_shop.id, links.find_by(store: :bookshop_org).id
        assert_equal 0, BuyLink.where(purchasable_type: "Books::Book", purchasable_id: @source.id).count
      end

      test "buy links: the source's legacy code is carried onto a target row that has none" do
        BuyLink.create!(purchasable: @source, store: :bookshop_org, code: "9780000000002", legacy_code: "9780000000002", status: :unchecked)
        target_shop = BuyLink.create!(purchasable: @target, store: :bookshop_org, code: "9781111111111", status: :available)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        target_shop.reload
        assert_equal "9780000000002", target_shop.legacy_code
        assert_equal "9781111111111", target_shop.code
        assert_equal 1, merger.stats[:buy_links_dropped]
      end

      test "buy links: a codeless unchecked target row also takes the source's code" do
        BuyLink.create!(purchasable: @source, store: :bookshop_org, code: "9780000000002", legacy_code: "9780000000002", status: :unchecked)
        target_shop = BuyLink.create!(purchasable: @target, store: :bookshop_org, status: :unchecked, checked_at: Time.current)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        target_shop.reload
        assert_equal ["9780000000002", "9780000000002"], [target_shop.code, target_shop.legacy_code]
        assert_nil target_shop.checked_at
      end

      test "buy links: a pinned target row keeps its code when the legacy code is carried" do
        BuyLink.create!(purchasable: @source, store: :bookshop_org, code: "9780000000002", legacy_code: "9780000000002", status: :unchecked)
        target_shop = BuyLink.create!(purchasable: @target, store: :bookshop_org, status: :unchecked, pinned_code: "9780306406157")

        ::Books::Book::Merger.call(source: @source, target: @target)

        target_shop.reload
        assert_equal "9780000000002", target_shop.legacy_code
        assert_nil target_shop.code
      end

      test "buy links: the target gets an Amazon pick from the source's moved edition" do
        edition = @source.editions.create!(
          title: "Moved", book_binding: :hardcover, popularity: 1, language: languages(:english), metadata: {}
        )
        edition.identifiers.create!(identifier_type: :books_edition_asin, value: "B00MERGE1")

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        amazon = @target.buy_links.reload.find_by(store: :amazon)
        assert_equal "B00MERGE1", amazon.code
        assert amazon.available?
      end

      test "buy links: a failing Sync never fails the merge" do
        ::Services::Books::BuyLinks::Sync.stubs(:call).raises(StandardError, "boom")

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?
      end

      test "merges successfully and returns the target book" do
        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal @target, result.data
        assert_equal [], result.errors
      end

      test "records a legacy-origin source as merged into the target, and the destroy keeps it" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        source = ::Books::Book.create!(id: 1_002, title: "Legacy Duplicate")

        result = ::Books::Book::Merger.call(source: source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal @target.id, RecordRedirect.find_by!(item_type: "Books::Book", from_id: 1_002).to_id
      end

      test "destroys the source book" do
        source_id = @source.id

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not ::Books::Book.exists?(source_id)
      end

      # Submissions follow the book they were made for (user-added books, spec section 5)

      def provisional_book(title)
        ::Books::Book.create!(title: title, provisional: true)
      end

      def sub(book, review_status, created_book: true)
        ::Books::BookSubmission.create!(
          user: users(:regular_user), input_method: :goodreads, goodreads_book_id: rand(1_000_000..9_999_999),
          fingerprint: SecureRandom.hex(4), status: :added, review_status: review_status, created_book: created_book,
          book: book, lease_token: "tok", lease_expires_at: 1.hour.from_now
        )
      end

      def review(row) = row.reload.review_status

      test "a provisional source merged into a catalog target: its rows follow and close merged, matched ones too" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        source = provisional_book("Source P")
        pending = sub(source, :pending)
        flagged = sub(source, :needs_human)
        matched = sub(source, :not_needed, created_book: false)
        own = sub(@target, :not_needed, created_book: false)

        result = ::Books::Book::Merger.call(source: source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal %w[merged merged merged not_needed], [pending, flagged, matched, own].map { review(it) }
        assert_equal [@target.id], [pending, flagged, matched].map { it.reload.book_id }.uniq
        assert_equal ["system", nil], [pending.reviewed_via, pending.lease_token]
        assert_not pending.user_added?
      end

      test "a provisional source merged into a provisional target: its rows follow and stay as they were" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        source = provisional_book("Source P")
        target = provisional_book("Target P")
        pending = sub(source, :pending)
        matched = sub(source, :not_needed, created_book: false)
        own = sub(target, :pending)

        assert ::Books::Book::Merger.call(source: source, target: target).success?

        assert_equal %w[pending not_needed pending], [pending, matched, own].map { review(it) }
        assert_equal [target.id], [pending, matched, own].map { it.reload.book_id }.uniq
        assert pending.user_added?
        assert_equal "tok", pending.lease_token
      end

      test "a catalog source folded into a provisional target makes the target public: its own rows close approved" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        target = provisional_book("Target P")
        own = sub(target, :pending)
        own_matched = sub(target, :not_needed, created_book: false)
        from_catalog = sub(@source, :not_needed, created_book: false)

        assert ::Books::Book::Merger.call(source: @source, target: target).success?

        assert_not target.reload.provisional?
        assert_equal %w[approved approved not_needed], [own, own_matched, from_catalog].map { review(it) }
        assert_equal "system", own.reviewed_via
        assert_nil own.lease_token
      end

      test "a catalog source merged into a catalog target changes no submission" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        matched = sub(@source, :not_needed, created_book: false)
        own = sub(@target, :not_needed, created_book: false)

        assert ::Books::Book::Merger.call(source: @source, target: @target).success?

        assert_equal %w[not_needed not_needed], [matched, own].map { review(it) }
        assert_equal [@target.id, @target.id], [matched.book_id, own.book_id]
      end

      test "the acting admin and surface are recorded on rows the merge closes" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        source = provisional_book("Source P")
        row = sub(source, :pending)
        Current.acting_user = users(:admin_user)
        Current.acting_via = "api"

        assert ::Books::Book::Merger.call(source: source, target: @target).success?

        assert_equal ["api", users(:admin_user).id], [row.reload.reviewed_via, row.reviewed_by_id]
      ensure
        Current.reset
      end

      test "approved rows moved onto a public survivor become merged, keep their review, and leave no user-added badge" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        source = provisional_book("Source P")
        approved = sub(source, :approved)
        approved.update!(reviewed_via: :admin_ui, reviewed_by: users(:admin_user), reviewed_at: 3.days.ago.change(usec: 0),
          review_note: "good", review_sources: ["https://example.test/a"])
        before = approved.reload.attributes.slice("reviewed_via", "reviewed_by_id", "reviewed_at", "review_note", "review_sources", "created_book")
        own_approved = sub(@target, :approved)

        assert ::Books::Book::Merger.call(source: source, target: @target).success?

        approved.reload
        assert_equal "merged", approved.review_status
        assert_equal before, approved.attributes.slice("reviewed_via", "reviewed_by_id", "reviewed_at", "review_note", "review_sources", "created_book")
        assert_not approved.user_added?
        assert_equal "approved", own_approved.reload.review_status
      end

      test "an approved row and a pending row on a catalog source close merged when the survivor is public" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        approved = sub(@source, :approved)
        pending = sub(@source, :pending)

        assert ::Books::Book::Merger.call(source: @source, target: @target).success?

        assert_equal %w[merged merged], [approved, pending].map { review(it) }
        assert_not approved.user_added?
      end

      test "an approved row moved onto a provisional survivor that stays provisional is left alone" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        source = provisional_book("Source P")
        target = provisional_book("Target P")
        approved = sub(source, :approved)

        assert ::Books::Book::Merger.call(source: source, target: target).success?

        assert_equal "approved", review(approved)
      end

      test "a merge that rolls back changes no submission" do
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        source = provisional_book("Source P")
        row = sub(source, :pending)
        matched = sub(source, :not_needed, created_book: false)
        ::Services::DuplicateCandidates::RecordMerge.stubs(:call).raises("boom")

        assert_not ::Books::Book::Merger.call(source: source, target: @target).success?

        assert_equal [source.id, source.id], [row.reload.book_id, matched.reload.book_id]
        assert_equal %w[pending not_needed], [row.review_status, matched.review_status]
        assert_equal "tok", row.lease_token
      end

      test "refuses to merge a book with itself" do
        result = ::Books::Book::Merger.call(source: @source, target: @source)

        assert_not result.success?
        assert_nil result.data
        assert_equal ["Cannot merge a book with itself"], result.errors
        assert ::Books::Book.exists?(@source.id)
      end

      test "merging a catalog book into a provisional one leaves a catalog book" do
        @target.update!(provisional: true)

        ::Books::Book::Merger.call(source: @source, target: @target)

        refute @target.reload.provisional?
      end

      test "merging two provisional books leaves a provisional book" do
        @source.update!(provisional: true)
        @target.update!(provisional: true)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert @target.reload.provisional?
      end

      test "rolls the whole merge back when a step raises" do
        ::Books::Book::Merger.any_instance.stubs(:merge_all_associations)
          .raises(StandardError.new("boom"))

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not result.success?
        assert_nil result.data
        assert_equal ["boom"], result.errors
        assert ::Books::Book.exists?(@source.id), "source must survive a failed merge"
      end

      test "rolls back writes already made when a later step raises" do
        identifier = Identifier.create!(
          identifiable: @source, identifier_type: :books_work_isbn10, value: "0140449132"
        )
        ::Books::Book::Merger.any_instance.stubs(:reconcile_scalars)
          .raises(StandardError.new("boom"))

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not result.success?
        assert_equal @source.id, identifier.reload.identifiable_id,
          "the identifier move must have rolled back"
        assert ::Books::Book.exists?(@source.id)
      end

      test "moves editions to the target" do
        edition = ::Books::Edition.create!(book: @source, title: "Pevear translation")

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, edition.reload.book_id
      end

      test "moves Goodreads editions to the target" do
        edition = ::Books::GoodreadsEdition.create!(goodreads_book_id: 123, title: "Crime and Punishment",
          primary_author: "Fyodor Dostoevsky", signature: "crime", book: @source, resolution: :matched,
          resolved_at: Time.current)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, edition.reload.book_id
      end

      test "moves external links to the target" do
        link = ExternalLink.create!(
          parent: @source, name: "Wikipedia", url: "https://example.com/cp", source: :wikipedia
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, link.reload.parent_id
      end

      test "moves ai chats to the target" do
        chat = AiChat.create!(parent: @source, chat_type: :general, model: "gpt-4", provider: :openai)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, chat.reload.parent_id
      end

      test "moves enrichments to the target" do
        row = Enrichment.create!(enrichable: @source, kind: "books.book_facts", outcome: :nothing_to_apply)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, row.reload.enrichable_id
        assert_equal "Books::Book", row.enrichable_type
      end

      test "moves queue rows to the target" do
        row = EnrichmentRequest.create!(enrichable: @source, kind: "books.origin", reason: "missing")

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target, row.reload.enrichable
      end

      test "moves images to the target" do
        image = attach_image(@source, primary: false)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, image.reload.parent_id
      end

      test "demotes a moved primary image when the target already has one" do
        attach_image(@target, primary: true)
        moved = attach_image(@source, primary: true)

        ::Books::Book::Merger.call(source: @source, target: @target)

        moved.reload
        assert_equal @target.id, moved.parent_id
        assert_not moved.primary, "two primary images on one book is the bug this prevents"
      end

      test "keeps a moved primary image when the target has none" do
        moved = attach_image(@source, primary: true)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert moved.reload.primary
      end

      test "moves an identifier the target does not already have" do
        identifier = Identifier.create!(
          identifiable: @source, identifier_type: :books_work_isbn10, value: "0140449132"
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, identifier.reload.identifiable_id
      end

      test "drops a source identifier the target already has" do
        Identifier.create!(
          identifiable: @target, identifier_type: :books_work_isbn10, value: "0140449132"
        )
        duplicate = Identifier.create!(
          identifiable: @source, identifier_type: :books_work_isbn10, value: "0140449132"
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not Identifier.exists?(duplicate.id)
        assert_equal 1, Identifier.where(
          identifiable_type: "Books::Book", identifiable_id: @target.id,
          identifier_type: "books_work_isbn10", value: "0140449132"
        ).count
      end

      test "a duplicate identifier keeps the more trusted source" do
        Identifier.create!(identifiable: @source, identifier_type: :books_work_isbn10, value: "0140449132", source: :open_library)
        Identifier.create!(identifiable: @target, identifier_type: :books_work_isbn10, value: "0140449132", source: :legacy)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal ["open_library"], Identifier.where(identifiable: @target, identifier_type: :books_work_isbn10, value: "0140449132").pluck(:source)
      end

      test "a less trusted duplicate never downgrades the target's row" do
        Identifier.create!(identifiable: @source, identifier_type: :books_work_isbn10, value: "0140449132", source: :legacy)
        Identifier.create!(identifiable: @target, identifier_type: :books_work_isbn10, value: "0140449132", source: :worldcat)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal ["worldcat"], Identifier.where(identifiable: @target, identifier_type: :books_work_isbn10, value: "0140449132").pluck(:source)
      end

      test "a moved identifier keeps its source" do
        Identifier.create!(identifiable: @source, identifier_type: :books_work_oclc_id, value: "424242", source: :worldcat)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert Identifier.find_by!(identifiable: @target, identifier_type: :books_work_oclc_id, value: "424242").source_worldcat?
      end

      test "keeps only the target's real origin and destroys the source's" do
        link = ::Books::BookCountry.create!(book: @source, country: books_countries(:japanese))
        before = books_countries(:japanese).reload.book_count

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        assert_equal 0, merger.stats[:book_countries]
        assert_not ::Books::BookCountry.exists?(link.id)
        assert_equal [books_countries(:french).id], @target.book_countries.pluck(:country_id)
        assert_equal before - 1, books_countries(:japanese).reload.book_count
        assert_equal 0, @target.book_countries.where(country: books_countries(:japanese)).count
      end

      test "a placeholder origin on the target is replaced by the source's real origin" do
        @target.book_countries.destroy_all
        ::Books::BookCountry.create!(book: @target, country: books_countries(:unknown))
        ::Books::BookCountry.create!(book: @source, country: books_countries(:japanese))

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        assert_equal [books_countries(:japanese).id], @target.book_countries.reload.pluck(:country_id)
        assert_equal 0, books_countries(:unknown).reload.book_count
        assert_equal 1, merger.stats[:book_countries]
      end

      test "a target with no origin takes the source's" do
        @target.book_countries.destroy_all
        link = ::Books::BookCountry.create!(book: @source, country: books_countries(:japanese))

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        assert_equal 1, merger.stats[:book_countries]
        assert_equal @target.id, link.reload.book_id
      end

      test "drops a source country the target already has and keeps the counter honest" do
        country = books_countries(:french) # war_and_peace already links to this
        duplicate = ::Books::BookCountry.create!(book: @source, country: country)
        before = country.reload.book_count

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not ::Books::BookCountry.exists?(duplicate.id)
        assert_equal before - 1, country.reload.book_count,
          "the drop must go through destroy! so the counter_cache decrements"
      end

      test "moves a series link the target does not already have" do
        link = books_series_books(:asoiaf_novella) # belongs to crime_and_punishment

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, link.reload.book_id
      end

      test "drops a source series link the target already has" do
        series = books_series(:asoiaf)
        ::Books::SeriesBook.create!(series: series, book: @target, position: 9)
        duplicate = books_series_books(:asoiaf_novella)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not ::Books::SeriesBook.exists?(duplicate.id)
        assert_equal 1, ::Books::SeriesBook.where(series: series, book: @target).count
      end

      test "copies a category of a type the target has none of" do
        category = ::Books::Category.create!(name: "Russian Realism", category_type: :subject)
        CategoryItem.create!(category: category, item: @source)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert CategoryItem.exists?(category_id: category.id, item: @target)
      end

      test "does not duplicate a category the target already has" do
        category = ::Books::Category.create!(name: "Russian Realism", category_type: :genre)
        CategoryItem.create!(category: category, item: @target)
        CategoryItem.create!(category: category, item: @source)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal 1, CategoryItem.where(category_id: category.id, item_type: "Books::Book",
          item_id: @target.id).count
      end

      test "moves a description the target does not already have" do
        description = Description.create!(
          describable: @source, kind: :blurb, locale: "en", source: :ai_generated, content: "A summary."
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, description.reload.describable_id
      end

      test "drops a source description that collides on kind, locale, source and source_name" do
        Description.create!(
          describable: @target, kind: :blurb, locale: "en", source: :ai_generated, content: "Target's."
        )
        duplicate = Description.create!(
          describable: @source, kind: :blurb, locale: "en", source: :ai_generated, content: "Source's."
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not Description.exists?(duplicate.id)
      end

      test "demotes a moved preferred description when the target already has one for that key" do
        Description.create!(
          describable: @target, kind: :blurb, locale: "en", source: :ai_generated,
          content: "Target's.", rank: :preferred
        )
        moved = Description.create!(
          describable: @source, kind: :blurb, locale: "en", source: :manual,
          content: "Source's.", rank: :preferred
        )

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        moved.reload
        assert_equal @target.id, moved.describable_id
        assert_not moved.preferred?, "two preferred rows for one kind+locale violates the index"
      end

      test "moves a list item to the target" do
        list = lists(:basic_list)
        item = ListItem.create!(list: list, listable: @source, position: 3)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, item.reload.listable_id
      end

      test "promotes verified when the target is already on the list unverified" do
        list = lists(:basic_list)
        survivor = ListItem.create!(list: list, listable: @target, position: 1, verified: false)
        dropped = ListItem.create!(list: list, listable: @source, position: 2, verified: true)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert survivor.reload.verified, "verified must survive the collision"
        assert_not ListItem.exists?(dropped.id)
      end

      # merge_list_items writes through update!/create!, which the ListItem
      # validation rejects once the list is auto_generated. Without the skip this
      # is a 500 in production admin the first time a merged book happens to sit
      # on that list.
      test "merges a book that sits on an auto-generated list without touching that list" do
        list = lists(:basic_list)
        item = ListItem.create!(list: list, listable: @source, position: 3)
        list.update!(auto_generated_kind: :user_favorites)

        # This test hand-crafts the auto-generated-list scenario without going
        # through the real generator; stub the merger's own regeneration call so a
        # real rebuild from live user_list_items can't blow away this row.
        GenerateUserFavoritesListsJob.stubs(:perform_async)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        # The row was left where it was and died with the source's cascade; the
        # merger never wrote a row of its own onto the generated list.
        assert_not ListItem.exists?(item.id)
        assert_nil ListItem.find_by(list: list, listable: @target)
      end

      test "does not promote verified on an auto-generated list" do
        list = lists(:basic_list)
        ListItem.create!(list: list, listable: @target, position: 1, verified: false)
        ListItem.create!(list: list, listable: @source, position: 2, verified: true)
        list.update!(auto_generated_kind: :user_favorites)

        GenerateUserFavoritesListsJob.stubs(:perform_async)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        survivor = ListItem.find_by(list: list, listable: @target)
        assert_not survivor.verified, "the generator owns this row; the merger must not edit it"
      end

      test "moves a personal list entry to the target" do
        user_list = user_lists(:regular_user_books_favorites)
        # This fixture row already links the list to @target; clear it so this test
        # exercises the no-collision branch, which repoints rather than drops.
        user_list_items(:regular_user_books_item_1).destroy!
        entry = UserListItem.create!(user_list: user_list, listable: @source, position: 5)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, entry.reload.listable_id
      end

      test "drops a personal list entry when the target is already in that list" do
        user_list = user_lists(:regular_user_books_favorites)
        # user_list_items(:regular_user_books_item_1) already links this list to @target.
        duplicate = UserListItem.create!(user_list: user_list, listable: @source, position: 2)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not UserListItem.exists?(duplicate.id)
        assert_equal 1, UserListItem.where(user_list: user_list, listable: @target).count
      end

      test "purges a public reading goal when a dated Books Read entry moves" do
        completed_on = Date.new(2027, 1, 1)
        goal = create_reading_goal(completed_on: completed_on)
        create_reading_goal(completed_on: completed_on, name: "Private goal", public: false)
        entry = add_read_entry(@source, completed_on: completed_on)
        expected_urls = [reading_goal_url(goal)]
        ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async)
          .with("books", expected_urls)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal @target.id, entry.reload.listable_id
      end

      test "purges a public reading goal when a dated Books Read entry is deduplicated" do
        completed_on = Date.new(2027, 1, 1)
        goal = create_reading_goal(completed_on: completed_on)
        duplicate = add_read_entry(@source, completed_on: completed_on)
        add_read_entry(@target, completed_on: completed_on)
        ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async)
          .with("books", [reading_goal_url(goal)])

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_not UserListItem.exists?(duplicate.id)
      end

      test "does not purge reading goals for undated Read or non-Read memberships" do
        completed_on = Date.new(2027, 1, 1)
        create_reading_goal(completed_on: completed_on)
        add_read_entry(@source, completed_on: nil)
        reading_list = ::Books::UserList.create!(
          user: users(:regular_user),
          name: ::Books::UserList.default_list_name_for(:reading),
          list_type: :reading
        )
        reading_list.user_list_items.create!(listable: @source, completed_on: completed_on)
        ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async).never

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
      end

      test "does not purge reading goals when the merge rolls back" do
        completed_on = Date.new(2027, 1, 1)
        create_reading_goal(completed_on: completed_on)
        entry = add_read_entry(@source, completed_on: completed_on)
        ::Books::Book::Merger.any_instance.stubs(:reconcile_scalars)
          .raises(StandardError.new("boom"))
        ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async).never

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not result.success?
        assert_equal @source.id, entry.reload.listable_id
      end

      test "captures page two before a 25-item public goal loses a deduplicated entry" do
        completed_on = Date.new(2027, 1, 1)
        goal = create_reading_goal(completed_on: completed_on)
        add_read_entry(@source, completed_on: completed_on)
        add_read_entry(@target, completed_on: completed_on)
        23.times do |index|
          book = ::Books::Book.create!(
            title: "Merger goal book #{index}",
            slug: "merger-goal-book-#{index}"
          )
          add_read_entry(book, completed_on: completed_on)
        end
        expected_urls = [reading_goal_url(goal), "#{reading_goal_url(goal)}/page/2"]
        assert_equal 25, Services::Books::ReadingGoals::ProgressQuery.call(goal: goal).count
        ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async)
          .with("books", expected_urls)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal 24, Services::Books::ReadingGoals::ProgressQuery.call(goal: goal).count
      end

      test "moves a review to the target" do
        # password_user reviews NEITHER fixture book, so this genuinely exercises the
        # repoint branch. regular_user reviews both, which would exercise the drop.
        review = Review.create!(user: users(:password_user), reviewable: @source, rating: 4)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, review.reload.reviewable_id
      end

      test "drops a source review when the same user already reviewed the target" do
        # The fixtures already ARE this scenario: regular_user reviews both books.
        kept = reviews(:regular_user_war_and_peace)
        dropped = reviews(:regular_user_crime_and_punishment)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not Review.exists?(dropped.id)
        assert Review.exists?(kept.id)
        assert_equal 1, Review.where(user: users(:regular_user), reviewable: @target).count
      end

      test "recalculates the target's review summary after moving reviews" do
        Services::Reviews::SummaryRecalculator.expects(:recalculate)
          .with("Books::Book", @target.id)
          .once

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
      end

      # Reader corrections die with the source: Correctable's dependent: :destroy,
      # and a reader's "this is a dupe of X" is answered by the merge itself. Agent
      # corrections that are still unresolved are moved (see the tests below).
      # See docs/superpowers/specs/2026-08-23-record-merge-design.md.
      test "lets the source's reader corrections die with it rather than moving them" do
        source_correction_ids = Correction.where(correctable: @source).pluck(:id)
        target_count_before = Correction.where(correctable: @target).count
        assert_operator source_correction_ids.size, :>, 0,
          "fixture precondition: the source must carry corrections for this test to mean anything"
        assert Correction.where(id: source_correction_ids).all?(&:reader?)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_empty Correction.where(id: source_correction_ids),
          "the duplicate's corrections must die with it"
        assert_equal target_count_before, Correction.where(correctable: @target).count,
          "the survivor's own corrections must be untouched, and none moved onto it"
      end

      test "moves unresolved agent corrections to the target, noting where they came from, and keeps the lease" do
        pending = Correction.create!(correctable: @source, source: :agent, notes: "Wrong year", status: :pending,
          lease_token: "tok", lease_expires_at: 1.hour.from_now)
        human = Correction.create!(correctable: @source, source: :agent, notes: "Needs eyes", status: :needs_human)
        reader = Correction.create!(correctable: @source, notes: "reader says dupe")
        resolved = Correction.create!(correctable: @source, source: :agent, notes: "done", status: :resolved)
        rejected = Correction.create!(correctable: @source, source: :agent, notes: "no", status: :rejected)
        lease_expiry = pending.reload.lease_expires_at

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        line = "--- #{Date.current.iso8601} moved from book #{@source.id} by merge ---"
        assert_equal [@target.id, "Wrong year\n#{line}", "tok", lease_expiry],
          [pending.reload.correctable_id, pending.notes, pending.lease_token, pending.lease_expires_at]
        assert_equal ["Books::Book", @target.id, "Needs eyes\n#{line}"],
          [human.reload.correctable_type, human.correctable_id, human.notes]
        assert_empty Correction.where(id: [reader.id, resolved.id, rejected.id])
      end

      test "a moved agent correction already at the notes cap keeps its notes and can still be resolved" do
        full = "x" * Correction::MAX_NOTES_LENGTH
        correction = Correction.create!(correctable: @source, source: :agent, notes: full, status: :pending)

        ::Books::Book::Merger.call(source: @source, target: @target)

        correction.reload
        assert_equal [@target.id, Correction::MAX_NOTES_LENGTH], [correction.correctable_id, correction.notes.length]
        assert correction.valid?
        assert correction.update!(status: :resolved)
      end

      test "undoing a merge puts a moved agent correction back on the source, once" do
        correction = Correction.create!(correctable: @source, source: :agent, notes: "Wrong year", status: :pending)
        resolved = Correction.create!(correctable: @source, source: :agent, notes: "done", status: :resolved)
        ::Services::RankingConfigurations::RequestRefresh.stubs(:call_for_ids)
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        ::Books::Book::Merger.call(source: @source, target: @target)

        undone = ::Services::Books::UndoMerge.call(item_type: "Books::Book", source_id: @source.id, note: "wrong merge")

        assert undone.success?, undone.errors.inspect
        assert_equal [@source.id, "Wrong year"], [correction.reload.correctable_id, correction.notes]
        assert_equal 1, Correction.where(id: correction.id).count
        assert_equal @source.id, resolved.reload.correctable_id
        assert_equal 0, Correction.where(correctable: @target, notes: "Wrong year").count
      end

      test "moves a book relationship to the target" do
        relationship = ::Books::BookRelationship.create!(
          book: @source, related_book: books_books(:got), relation_type: :related_to
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, relationship.reload.book_id
      end

      test "drops a relationship that would make the target relate to itself" do
        relationship = ::Books::BookRelationship.create!(
          book: @source, related_book: @target, relation_type: :related_to
        )

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "a self-relation must be dropped, not roll the merge back"
        assert_not ::Books::BookRelationship.exists?(relationship.id)
      end

      test "drops a relationship the target already holds" do
        other = books_books(:got)
        ::Books::BookRelationship.create!(
          book: @target, related_book: other, relation_type: :related_to
        )
        duplicate = ::Books::BookRelationship.create!(
          book: @source, related_book: other, relation_type: :related_to
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not ::Books::BookRelationship.exists?(duplicate.id)
      end

      test "moves an inverse book relationship to the target" do
        relationship = ::Books::BookRelationship.create!(
          book: books_books(:got), related_book: @source, relation_type: :related_to
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, relationship.reload.related_book_id
      end

      test "drops an inverse relationship that would make the target relate to itself" do
        relationship = ::Books::BookRelationship.create!(
          book: @target, related_book: @source, relation_type: :related_to
        )

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "a self-relation must be dropped, not roll the merge back"
        assert_not ::Books::BookRelationship.exists?(relationship.id)
      end

      test "drops an inverse relationship the target already holds" do
        other = books_books(:got)
        ::Books::BookRelationship.create!(
          book: other, related_book: @target, relation_type: :related_to
        )
        duplicate = ::Books::BookRelationship.create!(
          book: other, related_book: @source, relation_type: :related_to
        )

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not ::Books::BookRelationship.exists?(duplicate.id)
      end

      # books_series.representative_book_id is on_delete: nullify. Without an
      # explicit repoint the merge silently blanks the series' representative
      # instead of pointing it at the survivor.
      test "repoints a series whose representative book was the source" do
        series = books_series(:asoiaf)
        series.update!(representative_book: @source)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal @target.id, series.reload.representative_book_id
      end

      test "transfers authors when the target has none, renumbering position from 1" do
        target = books_books(:crime_and_punishment) # has no authors
        source = books_books(:got)                  # has king at position 1
        ::Books::BookAuthor.create!(
          book: source, author: books_authors(:tolstoy), position: 7
        )

        result = ::Books::Book::Merger.call(source: source, target: target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        positions = target.reload.book_authors.order(:position).pluck(:position)
        assert_equal [1, 2], positions, "positions must be renumbered 1..n"
        assert_equal 2, target.authors.count
      end

      test "does not transfer authors when the target already has one" do
        # @target (war_and_peace) already has tolstoy.
        ::Books::BookAuthor.create!(
          book: @source, author: books_authors(:king), position: 1
        )

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal [books_authors(:tolstoy)], @target.reload.authors.to_a
        assert_equal 1, merger.stats[:book_authors_not_transferred]
        king = books_authors(:king)
        assert_equal [{id: king.id, name: king.name}], merger.stats[:dropped_authors]
      end

      test "an author already on the target is not counted as dropped" do
        ::Books::BookAuthor.create!(book: @source, author: books_authors(:tolstoy), position: 1)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal [books_authors(:tolstoy)], @target.reload.authors.to_a
        assert_equal 0, merger.stats[:book_authors_not_transferred]
        assert_empty merger.stats[:dropped_authors]
      end

      test "only authors missing from the target are counted as dropped" do
        ::Books::BookAuthor.create!(book: @source, author: books_authors(:tolstoy), position: 1)
        ::Books::BookAuthor.create!(book: @source, author: books_authors(:king), position: 2)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        king = books_authors(:king)
        assert_equal 1, merger.stats[:book_authors_not_transferred]
        assert_equal [{id: king.id, name: king.name}], merger.stats[:dropped_authors]
      end

      test "a transfer leaves nothing dropped" do
        target = books_books(:crime_and_punishment) # has no authors
        source = books_books(:got)                  # has king

        merger = ::Books::Book::Merger.new(source: source, target: target)
        merger.call

        assert_equal 0, merger.stats[:book_authors_not_transferred]
        assert_empty merger.stats[:dropped_authors]
        assert_empty merger.stats[:dropped_credits]
      end

      test "transfers credits when the target has none" do
        target = books_books(:crime_and_punishment)
        source = books_books(:got)
        credit = ::Books::Credit.create!(
          author: books_authors(:garnett), creditable: source, role: :translator
        )

        result = ::Books::Book::Merger.call(source: source, target: target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal target.id, credit.reload.creditable_id
      end

      test "does not transfer credits when the target already has one" do
        ::Books::Credit.create!(
          author: books_authors(:garnett), creditable: @target, role: :translator
        )
        ::Books::Credit.create!(
          author: books_authors(:tolstoy), creditable: @source, role: :editor
        )

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal 1, @target.reload.credits.count
        assert_equal 1, merger.stats[:credits_not_transferred]
        tolstoy = books_authors(:tolstoy)
        assert_equal [{id: tolstoy.id, name: tolstoy.name, role: "editor"}], merger.stats[:dropped_credits]
      end

      test "a credit already on the target is not counted as dropped" do
        ::Books::Credit.create!(author: books_authors(:garnett), creditable: @target, role: :translator)
        ::Books::Credit.create!(author: books_authors(:garnett), creditable: @source, role: :translator)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        assert_equal 0, merger.stats[:credits_not_transferred]
        assert_empty merger.stats[:dropped_credits]
      end

      test "the same author in a different credit role is counted as dropped" do
        ::Books::Credit.create!(author: books_authors(:garnett), creditable: @target, role: :translator)
        ::Books::Credit.create!(author: books_authors(:garnett), creditable: @source, role: :editor)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        garnett = books_authors(:garnett)
        assert_equal 1, merger.stats[:credits_not_transferred]
        assert_equal [{id: garnett.id, name: garnett.name, role: "editor"}], merger.stats[:dropped_credits]
      end

      test "gates authors and credits independently" do
        # Target has an author but no credits: authors stay, credits move.
        credit = ::Books::Credit.create!(
          author: books_authors(:garnett), creditable: @source, role: :translator
        )
        ::Books::BookAuthor.create!(book: @source, author: books_authors(:king), position: 1)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_equal 1, merger.stats[:book_authors_not_transferred]
        assert_equal @target.id, credit.reload.creditable_id
      end

      test "fills a blank field on the target from the source" do
        @source.update!(title: @target.title, subtitle: "A Novel in Six Parts")

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        assert_equal "A Novel in Six Parts", @target.reload.subtitle
        assert_includes merger.stats[:filled_fields], :subtitle
      end

      # Merging a translation into the English book must not leave the translation's subtitle, sort title or
      # description on it ("The Bible: Einheitsübersetzung…", "The One: Finde dein perfektes Match").
      test "takes no subtitle, sort title or description from a source with a different title" do
        @target.update_columns(subtitle: nil, sort_title: nil, description: nil)
        @source.update!(title: "Die Bibel", subtitle: "Einheitsübersetzung", sort_title: "Bibel, Die",
          description: "Die Heilige Schrift in der Einheitsübersetzung.")

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        @target.reload
        assert_equal [nil, nil, nil], [@target.subtitle, @target.sort_title, @target.description]
        assert_empty merger.stats[:filled_fields] & %i[subtitle sort_title description]
      end

      test "a source whose title differs only in case, punctuation or a leading article still fills the subtitle" do
        @target.update_columns(title: "The Poseidon Adventure", subtitle: nil)
        @source.update!(title: "Poseidon Adventure!", subtitle: "A Novel")

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal "A Novel", @target.reload.subtitle
      end

      test "a source with a different title still fills fields that do not depend on the title" do
        @target.update_columns(word_count: nil)
        @source.update!(title: "Die Bibel", word_count: 1500)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal 1500, @target.reload.word_count
      end

      test "never overwrites a non-blank field on the target" do
        @target.update!(subtitle: "The survivor's own subtitle")
        @source.update!(subtitle: "The duplicate's subtitle")

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal "The survivor's own subtitle", @target.reload.subtitle
      end

      test "takes the earlier first_published_year" do
        # crime_and_punishment is 1866, war_and_peace is 1869.
        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal 1866, @target.reload.first_published_year
      end

      test "keeps the target's year when the source's is later" do
        @source.update!(first_published_year: 1999)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal 1869, @target.reload.first_published_year
      end

      test "keeps the target's year when the source has none" do
        @source.update!(first_published_year: nil)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_equal 1869, @target.reload.first_published_year
      end

      test "merge moves rows with their status" do
        ::AlternateTitle.create!(titleable: @source, title: "Prestuplenie", source: :legacy, status: :review,
          verdict: :not_same_work, category: :variant, confidence: 0.6, decided_by: :ai)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        row = ::AlternateTitle.find_by!(titleable_type: "Books::Book", titleable_id: @target.id, normalized_title: "prestuplenie")
        assert_equal ["review", "not_same_work"], [row.status, row.verdict]
        main = ::AlternateTitle.find_by!(titleable_type: "Books::Book", titleable_id: @target.id, normalized_title: "crime and punishment")
        assert main.from_merge?
        added = merger.stats[:alternate_titles_added]
        assert_includes added, "Prestuplenie"
        assert_includes added, "Crime and Punishment"
      end

      test "merge removed wins over kept" do
        title = "The Treasure of the City of Ladies"
        ::AlternateTitle.create!(titleable: @source, title: title, source: :legacy, status: :removed, reason: "x")
        ::AlternateTitle.create!(titleable: @target, title: title, source: :legacy, status: :kept)

        ::Books::Book::Merger.call(source: @source, target: @target)

        rows = ::AlternateTitle.where(titleable_type: "Books::Book", titleable_id: @target.id, normalized_title: title.downcase)
        assert_equal ["removed"], rows.map(&:status)
        assert_not_includes @target.reload.alternate_titles, title
      end

      test "merge does not readd a removed source title" do
        ::AlternateTitle.create!(titleable: @target, title: "Crime and Punishment", source: :legacy, status: :removed)

        ::Books::Book::Merger.call(source: @source, target: @target)

        row = ::AlternateTitle.find_by!(titleable_type: "Books::Book", titleable_id: @target.id, normalized_title: "crime and punishment")
        assert row.removed?
        assert_not_includes @target.reload.alternate_titles, "Crime and Punishment"
      end

      test "absorbs the source title and its alternates into the target's alternate titles" do
        @source.update!(alternate_titles: ["Prestuplenie i nakazanie"])

        ::Books::Book::Merger.call(source: @source, target: @target)

        titles = @target.reload.alternate_titles
        assert_includes titles, "Crime and Punishment"
        assert_includes titles, "Prestuplenie i nakazanie"
        assert_includes titles, "Voyna i mir", "the target's own alternates must survive"
      end

      test "never lists the target's own title among its alternate titles" do
        @source.update!(title: "War and Peace", slug: "war-and-peace-duplicate")

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_not_includes @target.reload.alternate_titles, "War and Peace"
      end

      test "does not blank-fill amazon_enriched_at" do
        @source.update!(amazon_enriched_at: Time.current)

        ::Books::Book::Merger.call(source: @source, target: @target)

        assert_nil @target.reload.amazon_enriched_at,
          "filling this would let the enrichment sweep skip a book carrying " \
          "newly absorbed editions Amazon has never seen"
      end

      test "fills default_edition_id only after the source's editions have moved" do
        edition = ::Books::Edition.create!(book: @source, title: "Pevear translation")
        @source.update!(default_edition: edition)
        @target.update!(default_edition: nil)

        ::Books::Book::Merger.call(source: @source, target: @target)

        @target.reload
        assert_equal edition.id, @target.default_edition_id
        assert_equal @target.id, edition.reload.book_id,
          "the default edition must belong to the survivor, not to a deleted book"
      end

      test "queues a reindex for the target after the merge commits" do
        neutralize_scalar_confound

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "merge must succeed, not roll back: #{result.errors.inspect}"
        assert_nil merger.stats[:post_commit_error]
        assert SearchIndexRequest.exists?(
          parent_type: "Books::Book", parent_id: @target.id, action: "index_item"
        )
      end

      test "does not queue its own index request while migration suppression is on" do
        neutralize_scalar_confound
        Services::BooksMigration.stubs(:search_indexing_suppressed?).returns(true)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "merge must succeed, not roll back: #{result.errors.inspect}"
        assert_not SearchIndexRequest.exists?(
          parent_type: "Books::Book", parent_id: @target.id, action: "index_item"
        )
      end

      test "requests a delayed refresh of every affected configuration" do
        config = ranking_configurations(:books_global)
        RankedItem.create!(item: @source, ranking_configuration: config, rank: 5)
        ::Services::RankingConfigurations::RequestRefresh.expects(:call_for_ids).with([config.id], delay: 5.minutes).once
        GenerateUserFavoritesListsJob.stubs(:perform_async)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_nil merger.stats[:post_commit_error],
          "a violated Mocha expectation in a post-commit step is swallowed into this key"
      end

      test "defer_rankings leaves the ranking and favorites jobs to the caller, and names the configurations" do
        config = ranking_configurations(:books_global)
        RankedItem.create!(item: @source, ranking_configuration: config, rank: 5)
        ::Services::RankingConfigurations::RequestRefresh.expects(:call_for_ids).never
        GenerateUserFavoritesListsJob.expects(:perform_async).never

        merger = ::Books::Book::Merger.new(source: @source, target: @target, defer_rankings: true)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_nil merger.stats[:post_commit_error],
          "a violated Mocha expectation in a post-commit step is swallowed into this key"
        assert_equal [config.id], merger.affected_ranking_configurations
      end

      test "collects the source's ranking configurations before the destroy cascade" do
        config = ranking_configurations(:books_global)
        # Only the SOURCE is ranked. If the ids were collected after the destroy,
        # its ranked_items would already be gone and this job would never fire.
        RankedItem.create!(item: @source, ranking_configuration: config, rank: 5)

        ::Services::RankingConfigurations::RequestRefresh.expects(:call_for_ids).with([config.id], delay: 5.minutes).once
        GenerateUserFavoritesListsJob.stubs(:perform_async)

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        merger.call

        assert_nil merger.stats[:post_commit_error]
      end

      # The bug this whole change exists for: a session of merges in the admin
      # queued one full recalculation per merge per configuration.
      test "a burst of merges sharing configurations queues one refresh per configuration" do
        global = ranking_configurations(:books_global)
        member = ranking_configurations(:books_user)
        pairs = 3.times.map do |i|
          source = ::Books::Book.create!(title: "Burst Source #{i}")
          target = ::Books::Book.create!(title: "Burst Target #{i}")
          [global, member].each { |config| RankedItem.create!(item: source, ranking_configuration: config, rank: 900 + i) }
          [source, target]
        end

        Sidekiq::Testing.fake! do
          ::RankingConfigurations::RefreshJob.clear

          pairs.each do |source, target|
            merger = ::Books::Book::Merger.new(source: source, target: target)
            assert merger.call.success?
            assert_nil merger.stats[:post_commit_error]
          end

          assert_equal({global.id => 1, member.id => 1},
            ::RankingConfigurations::RefreshJob.jobs.map { |job| job["args"].first }.tally)
        end
      end

      test "a merge still commits when Redis is unreachable, and the configuration stays claimable" do
        config = ranking_configurations(:books_global)
        RankedItem.create!(item: @source, ranking_configuration: config, rank: 5)
        GenerateUserFavoritesListsJob.stubs(:perform_async)
        Sidekiq::Job::Setter.any_instance.stubs(:perform_in).raises(RedisClient::CannotConnectError, "redis is down")

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "Merger failed: #{result.errors.inspect}"
        assert_not ::Books::Book.exists?(@source.id)
        config.reload
        assert config.refresh_failed?
        assert config.refresh_claimable?
        assert_nil merger.stats[:post_commit_error]
        assert_match(/redis is down/, config.last_refresh_error)
      end

      test "rebuilds the generated favorites list after the merge commits" do
        GenerateUserFavoritesListsJob.expects(:perform_async).with("Books::UserList")

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, "Merger failed: #{result.errors.inspect}"
      end

      test "a post-commit failure is recorded but does not fail the merge" do
        source_id = @source.id
        GenerateUserFavoritesListsJob.stubs(:perform_async)
          .raises(StandardError.new("redis is down"))

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "the merge committed; reporting failure would be a lie"
        assert_equal "redis is down", merger.stats[:post_commit_error]
        assert_not ::Books::Book.exists?(source_id)
      end

      test "a reading goal cache enqueue failure does not fail the committed merge" do
        completed_on = Date.new(2027, 1, 1)
        create_reading_goal(completed_on: completed_on)
        add_read_entry(@source, completed_on: completed_on)
        source_id = @source.id
        ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          .raises(StandardError.new("purge redis is down"))

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "the merge committed; reporting failure would be a lie"
        assert_equal "purge redis is down", merger.stats[:post_commit_error]
        assert_not ::Books::Book.exists?(source_id)
      end

      test "purges reading goal caches when an earlier post-commit step fails" do
        completed_on = Date.new(2027, 1, 1)
        goal = create_reading_goal(completed_on: completed_on)
        add_read_entry(@source, completed_on: completed_on)
        GenerateUserFavoritesListsJob.stubs(:perform_async)
          .raises(StandardError.new("favorites redis is down"))
        ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async)
          .with("books", [reading_goal_url(goal)])

        merger = ::Books::Book::Merger.new(source: @source, target: @target)
        result = merger.call

        assert result.success?, "the merge committed; reporting failure would be a lie"
        assert_equal "favorites redis is down", merger.stats[:post_commit_error]
      end

      test "records the merge on duplicate_candidates and repoints match decisions to the target" do
        third = books_books(:combo_steinbeck)
        pair = ::Services::DuplicateCandidates::Flag.call(item_type: "Books::Book", ids: [@source.id, @target.id], source: :ai).data
        other_pair = ::Services::DuplicateCandidates::Flag.call(item_type: "Books::Book", ids: [@source.id, third.id], source: :ai).data
        decision = MatchDecision.create!(finder: "F", record: @source, outcome: :matched, confidence: :high, decided_by: :ai)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert pair.reload.merged?
        assert_equal [@target.id, third.id].minmax, [other_pair.reload.item_a_id, other_pair.item_b_id]
        assert_equal [@target.id, "Books::Book"], [decision.reload.record_id, decision.record_type]
      end

      test "category links keep their source and inherited links are rebuilt on the survivor" do
        us = ::Books::Category.create!(name: "United States", category_type: :location)
        chicago = ::Books::Category.create!(name: "Chicago", category_type: :location, parent: us)
        CategoryItem.create!(category: chicago, item: @source, source: :admin)
        CategoryItem.create!(category: us, item: @source, source: :inherited)

        ::Books::Book::Merger.new(source: @source, target: @target).call

        assert CategoryItem.exists?(category: chicago, item: @target, source: :admin)
        assert CategoryItem.exists?(category: us, item: @target, source: :inherited)
      end

      test "an admin link on the source upgrades the target's inherited link to the same category" do
        us = ::Books::Category.create!(name: "United States", category_type: :location)
        chicago = ::Books::Category.create!(name: "Chicago", category_type: :location, parent: us)
        CategoryItem.create!(category: chicago, item: @target, source: :admin)
        CategoryItem.create!(category: us, item: @target, source: :inherited)
        CategoryItem.create!(category: us, item: @source, source: :admin)

        ::Books::Book::Merger.new(source: @source, target: @target).call

        assert_equal ["admin"], CategoryItem.where(category: us, item: @target).map(&:source)
      end

      test "a source's set row moves when the survivor ends with the same subtitle" do
        @target.update_columns(subtitle: nil)
        @source.update_columns(subtitle: "A Novel", title: @target.title)
        HumanSetField.create!(settable: @source, field_name: "subtitle", set_via: :api)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal "A Novel", @target.reload.subtitle
        assert_equal ["subtitle"], @target.human_set_fields.pluck(:field_name)
      end

      test "a source's cleared row moves to a target whose field is blank" do
        @target.update_columns(subtitle: nil)
        @source.update_columns(subtitle: nil)
        ClearedField.create!(clearable: @source, field_name: "subtitle", cleared_via: :api)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal ["subtitle"], @target.reload.cleared_fields.pluck(:field_name)
        assert_equal 0, ClearedField.where(clearable_type: "Books::Book", clearable_id: @source.id).count
      end

      test "a source's cleared row is dropped when the target's field has a value" do
        @source.update_columns(first_published_year: nil)
        ClearedField.create!(clearable: @source, field_name: "first_published_year", cleared_via: :api)
        assert_not_nil @target.first_published_year

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_empty @target.reload.cleared_fields
        assert_equal 0, ClearedField.where(clearable_type: "Books::Book", clearable_id: @source.id).count
      end

      test "a source's cleared row is dropped when the merge fills the target's blank from the source" do
        @target.update_columns(subtitle: nil)
        @source.update_columns(subtitle: "Filled")
        @target.update_columns(title: @source.title)
        ClearedField.create!(clearable: @source, field_name: "subtitle", cleared_via: :api)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal "Filled", @target.reload.subtitle
        assert_empty @target.cleared_fields
      end

      test "the target keeps its own cleared row and the source's duplicate is dropped" do
        @target.update_columns(subtitle: nil)
        @source.update_columns(subtitle: nil)
        mine = ClearedField.create!(clearable: @target, field_name: "subtitle", cleared_via: :admin_ui)
        ClearedField.create!(clearable: @source, field_name: "subtitle", cleared_via: :api)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal [mine.id], @target.reload.cleared_fields.pluck(:id)
        assert_equal 0, ClearedField.where(clearable_type: "Books::Book", clearable_id: @source.id).count
      end

      test "the target's own cleared field is not filled from the source" do
        @source.update_columns(subtitle: "Source Subtitle", title: @target.title)
        @target.update_columns(subtitle: nil)
        mine = ClearedField.create!(clearable: @target, field_name: "subtitle", cleared_via: :admin_ui)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_nil @target.reload.subtitle
        assert_equal [mine.id], @target.cleared_fields.pluck(:id)
      end

      test "the target's own cleared first_published_year is not reconciled from the source" do
        @target.update_columns(first_published_year: nil)
        mine = ClearedField.create!(clearable: @target, field_name: "first_published_year", cleared_via: :api)
        assert_not_nil @source.first_published_year

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_nil @target.reload.first_published_year
        assert_equal [mine.id], @target.cleared_fields.pluck(:id)
      end

      test "the target's own set first_published_year is not replaced by the source's earlier year" do
        @target.update_columns(first_published_year: 1950)
        @source.update_columns(first_published_year: 1940)
        mine = HumanSetField.create!(settable: @target, field_name: "first_published_year", set_via: :admin_ui)

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_equal 1950, @target.reload.first_published_year
        assert_equal [mine.id], @target.human_set_fields.pluck(:id)
      end

      test "the target's own cleared original_language_id is not filled from the source" do
        @target.update_columns(original_language_id: nil)
        mine = ClearedField.create!(clearable: @target, field_name: "original_language_id", cleared_via: :api)
        assert_not_nil @source.original_language_id

        result = ::Books::Book::Merger.call(source: @source, target: @target)

        assert result.success?, result.errors.inspect
        assert_nil @target.reload.original_language_id
        assert_equal [mine.id], @target.cleared_fields.pluck(:id)
      end

      private

      def create_reading_goal(completed_on:, **attributes)
        ::Books::ReadingGoal.create!({
          user: users(:regular_user),
          name: "Merger reading goal",
          target_count: 12,
          starts_on: completed_on,
          ends_on: completed_on,
          public: true
        }.merge(attributes))
      end

      def add_read_entry(book, completed_on:)
        user_lists(:regular_user_books_read).user_list_items.create!(
          listable: book,
          completed_on: completed_on
        )
      end

      def reading_goal_url(goal)
        host = Rails.application.config.domains[:books]
        "https://#{host}/reading_goals/#{goal.id}"
      end

      def attach_image(book, primary:)
        book.images.create!(primary: primary) do |image|
          image.file.attach(
            io: StringIO.new("fake image data"),
            filename: "cover.jpg",
            content_type: "image/jpeg"
          )
        end
      end

      # Scalar reconciliation nearly always dirties the target -- absorbing the
      # duplicate's title alone does it -- and the resulting target.save! fires
      # SearchIndexable's own after_commit, creating exactly the index_item row the
      # reindex tests mean to attribute to the merger's explicit reindex. Pre-set
      # the two scalars the merge would otherwise change so target.changed? stays
      # false and the only index request can be the merger's own.
      #
      # A second, independent confound: crime_and_punishment carries two
      # categories war_and_peace does not (politics, france), so
      # merge_category_items' find_or_create_by! creates real CategoryItem rows on
      # the target. CategoryItem#queue_item_for_reindexing (an after_save,
      # unrelated to SearchIndexable) queues its own index_item request for every
      # one of those -- and, unlike SearchIndexable, it does not check
      # Services::BooksMigration.search_indexing_suppressed? at all. Silencing it
      # here keeps the only possible index request the merger's own explicit
      # reindex_target_book call.
      def neutralize_scalar_confound
        @target.update_columns(
          alternate_titles: [@source.title],
          first_published_year: @source.first_published_year
        )
        @target.reload
        CategoryItem.any_instance.stubs(:queue_item_for_reindexing)
      end
    end
  end
end
