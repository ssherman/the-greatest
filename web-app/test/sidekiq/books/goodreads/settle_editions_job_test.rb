# frozen_string_literal: true

require "test_helper"

class Books::Goodreads::SettleEditionsJobTest < ActiveSupport::TestCase
  include GoodreadsImportHelper

  SETTLE = Services::Books::GoodreadsImports::SettleEdition

  setup do
    stub_resolution_services
    # The resumed import would run inline and resolve again; these tests are
    # about the settle step. The resume has its own test below.
    Services::Books::GoodreadsImports::RunImport.stubs(:resume_waiting)
    @import = Books::GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
  end

  def waiting_edition(**attributes)
    edition = goodreads_edition(goodreads_book_id: 90_000_001, **attributes)
    decision = MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition, outcome: :unmatched,
      confidence: :high, decided_by: :rule)
    edition.update!(verification: :pending, match_decision: decision, pending_import: @import)
    @import.rows.create!(row_number: @import.rows.count + 1, goodreads_edition: edition)
    edition
  end

  test "runs on the default queue" do
    assert_equal "default", Books::Goodreads::SettleEditionsJob.get_sidekiq_options["queue"].to_s
  end

  test "a settled edition makes room for the import's next lookup" do
    settled = waiting_edition
    next_edition = goodreads_edition(goodreads_book_id: 90_000_002, title: "Next", signature: "next|anna brenner")
    next_edition.update!(verification: :pending, pending_import: @import)
    @import.rows.create!(row_number: 2, goodreads_edition: next_edition)
    stub_fetch_gate
    goodreads_page(goodreads_book_id: settled.goodreads_book_id)
    Rails.application.config.x.goodreads_imports.stubs(:lookups_in_line).returns(1)
    settled.update!(lookup_requested_at: Time.current)
    Books::Goodreads::FetchPageJob.expects(:request).with([90_000_002])

    Books::Goodreads::SettleEditionsJob.new.perform(settled.goodreads_book_id)

    assert_not_nil next_edition.reload.lookup_requested_at
  end

  test "settles every waiting edition of the id against its page" do
    honest = waiting_edition
    hostile = waiting_edition(title: "A Book Nobody Wrote", signature: Books::Goodreads::ExportRow.signature("A Book Nobody Wrote", "Anna Brenner"))
    goodreads_page(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [true, true], [honest.reload.verification_verified?, honest.book.provisional?]
    assert_equal [true, true], [hostile.reload.parked?, hostile.verification_mismatch?]
  end

  test "a page copied from the old site settles nothing: the edition keeps waiting and no book is created" do
    edition = waiting_edition
    goodreads_page(goodreads_book_id: 90_000_001, source: :legacy)

    assert_no_difference(["Books::Book.count", "Books::Author.count"]) do
      Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)
    end

    assert_equal [true, nil], [edition.reload.verification_pending?, edition.resolution]
  end

  test "an edition that fails records why on its waiting rows, and the rest still settle" do
    first = waiting_edition
    second = waiting_edition(title: "The Loud Year", signature: Books::Goodreads::ExportRow.signature("The Loud Year", "Anna Brenner"))
    SETTLE.expects(:call).twice.raises(RuntimeError, "boom").then.returns(nil)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal ["verification failed: RuntimeError: boom", nil], [first.import_rows.sole.error, second.import_rows.sole.error]
  end

  test "an edition that failed and then settles on a later run leaves no error on its rows" do
    edition = waiting_edition
    goodreads_page(goodreads_book_id: 90_000_001)
    SETTLE.stubs(:call).raises(RuntimeError, "boom")
    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)
    SETTLE.unstub(:call)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [true, nil], [edition.reload.created?, edition.import_rows.sole.error]
  end

  test "a book created unverified and then deleted is left for the finder, not created again" do
    book = Books::Book.create!(title: "The Quiet Year", provisional: true)
    edition = goodreads_edition(goodreads_book_id: 90_000_001, book: book, resolution: :created, verification: :unverified,
      resolved_at: 1.day.ago)
    @import.rows.create!(row_number: 1, goodreads_edition: edition)
    goodreads_page(goodreads_book_id: 90_000_001)
    book.destroy!

    assert_no_difference("Books::Book.count") { Books::Goodreads::SettleEditionsJob.new.perform(90_000_001) }

    assert_nil edition.reload.book_id
  end

  test "an edition that fails counts a failed day, leaves the line and waits; the third failed day sets its row aside" do
    freeze_time
    edition = waiting_edition
    goodreads_page(goodreads_book_id: 90_000_001)
    SETTLE.stubs(:call).raises(RuntimeError, "boom")
    row = edition.import_rows.sole

    3.times do |day|
      edition.update_columns(lookup_requested_at: Time.current, lookup_after: nil)
      Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)
      assert_equal day + 1, row.reload.lookup_failures
      travel 25.hours
    end

    assert_equal ["unchecked", "verification failed: RuntimeError: boom"], [row.reload.outcome, row.error]
    assert_equal [true, nil], [edition.reload.verification_not_needed?, edition.lookup_requested_at]
  end

  test "a failed edition that was not in the line counts nothing" do
    edition = waiting_edition
    goodreads_page(goodreads_book_id: 90_000_001)
    SETTLE.stubs(:call).raises(RuntimeError, "boom")
    # Asking for it again would settle it again at once, inline.
    Books::Goodreads::FetchPageJob.stubs(:request)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [0, true], [edition.import_rows.sole.lookup_failures, edition.reload.verification_pending?]
  end

  test "an edition with no page stays waiting and nothing is created" do
    edition = waiting_edition

    assert_no_difference("Books::Book.count") { Books::Goodreads::SettleEditionsJob.new.perform(90_000_001) }

    assert edition.reload.verification_pending?
  end

  test "one import failing to ask for its lookups stops neither the others nor the resume" do
    edition = waiting_edition
    other = Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
    other.rows.create!(row_number: 1, goodreads_edition: edition)
    asked = []
    Services::Books::GoodreadsImports::RequestLookups.stubs(:call).with { |import:, **| asked << import.id }.raises(RuntimeError, "boom").then.returns(nil)
    Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [@import.id, other.id].sort, asked.sort
  end

  test "a Postgres error re-raises" do
    waiting_edition
    SETTLE.stubs(:call).raises(ActiveRecord::StatementInvalid, "connection lost")

    assert_raises(ActiveRecord::StatementInvalid) { Books::Goodreads::SettleEditionsJob.new.perform(90_000_001) }
  end

  # A member import waiting on these editions, with the member's default lists.
  def import_waiting_on(editions, user:, status: :verifying)
    ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
    Services::UserLists::EnsureDefaults.call(user: user, domain: :books, existing: [])
    import = Books::GoodreadsImport.create!(user: user, status: status)
    editions.each_with_index do |edition, index|
      import.rows.create!(row_number: index + 1, goodreads_edition: edition, exclusive_shelf: "read")
    end
    import
  end

  def new_member(name)
    User.create!(email: "#{name}@example.com", role: :user, email_verified: false)
  end

  def read_titles(user)
    Books::UserList.find_by!(user: user, list_type: :read).user_list_items.map { |item| item.listable.title }
  end

  test "one of two waiting books settles: it goes on the list, the other keeps waiting, the import stays verifying" do
    settling = waiting_edition
    other = goodreads_edition(goodreads_book_id: 90_000_002, title: "Other", signature: "other|anna brenner")
    other.update!(verification: :pending, pending_import: @import)
    member = new_member("m0")
    import = import_waiting_on([settling, other], user: member)
    goodreads_page(goodreads_book_id: 90_000_001)
    # The real resume: this import still waits on the other book, so no run is pushed for it.
    Services::Books::GoodreadsImports::RunImport.unstub(:resume_waiting)
    pushed = []
    Books::Goodreads::RunImportJob.stubs(:push).with { |id, **| pushed << id }

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [[settling.reload.book.title], "verifying", ["pending", "applied"].sort],
      [read_titles(member), import.reload.status, import.rows.pluck(:outcome).sort]
    assert other.reload.verification_pending?
    assert_not_includes pushed, import.id
  end

  test "two imports waiting on one book both get it" do
    edition = waiting_edition
    first = new_member("m1")
    second = new_member("m2")
    import_waiting_on([edition], user: first)
    import_waiting_on([edition], user: second)
    goodreads_page(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [[edition.reload.book.title], [edition.book.title]], [read_titles(first), read_titles(second)]
  end

  test "one import failing to save does not stop another, nor the resume" do
    edition = waiting_edition
    first = import_waiting_on([edition], user: new_member("m3"))
    second = import_waiting_on([edition], user: new_member("m4"))
    saved = []
    Services::Books::GoodreadsImports::SaveSettled.stubs(:call).with do |import:, **|
      raise "boom" if import.id == first.id
      saved << import.id
      true
    end.returns(nil)
    Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with(goodreads_book_id: 90_000_001)
    goodreads_page(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_includes saved, second.id
    assert_not_includes saved, first.id
  end

  test "a page that says not found parks the row and adds nothing to the lists" do
    edition = waiting_edition
    member = new_member("m5")
    import = import_waiting_on([edition], user: member)
    goodreads_page(goodreads_book_id: 90_000_001, outcome: :not_found)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [[], "parked"], [read_titles(member), import.rows.sole.reload.outcome]
  end

  test "an import still parsing is not saved from outside" do
    edition = waiting_edition
    member = new_member("m6")
    import_waiting_on([edition], user: member, status: :parsing)
    goodreads_page(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [], read_titles(member)
  end

  test "a queued, resolving or writing import is saved, and the save leaves updated_at alone" do
    freeze_time
    edition = waiting_edition
    imports = {queued: new_member("m7"), resolving: new_member("m8"), writing: new_member("m9")}.map do |status, member|
      import_waiting_on([edition], user: member, status: status).tap { |import| import.update_columns(updated_at: 1.hour.ago) }
    end
    goodreads_page(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [[1, 1, 1], [1.hour.ago] * 3],
      [imports.map { |import| import.rows.applied.count }, imports.map { |import| import.reload.updated_at }]
  end

  test "a rejected import and a legacy replay import are not saved" do
    edition = waiting_edition
    rejected_user = new_member("m10")
    rejected = import_waiting_on([edition], user: rejected_user)
    rejected.update!(review_status: :rejected)
    replay_user = new_member("m11")
    replay = import_waiting_on([edition], user: replay_user)
    replay.update_columns(source: Books::GoodreadsImport.sources.fetch(:legacy_replay))
    goodreads_page(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [[], []], [read_titles(rejected_user), read_titles(replay_user)]
  end

  test "the book is on the list before lookups are asked for and before imports are resumed" do
    edition = waiting_edition
    member = new_member("order")
    import_waiting_on([edition], user: member)
    goodreads_page(goodreads_book_id: 90_000_001)
    seen = []
    Services::Books::GoodreadsImports::RequestLookups.expects(:for_goodreads_id).with { seen << [:lookups, read_titles(member).size] }
    Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with { |**| seen << [:resume, read_titles(member).size] }

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [[:lookups, 1], [:resume, 1]], seen
  end

  test "an import whose row is on another id, or already saved, is not saved by this id's page" do
    edition = waiting_edition
    other_member = new_member("other_id")
    other_edition = goodreads_edition(goodreads_book_id: 90_000_005, title: "Elsewhere", signature: "elsewhere|x")
    other_edition.update!(book: Books::Book.create!(title: "Elsewhere"), resolution: :matched, verification: :not_needed)
    other_import = import_waiting_on([other_edition], user: other_member)
    saved_member = new_member("saved_already")
    saved_import = import_waiting_on([edition], user: saved_member)
    saved_import.rows.update_all(outcome: Books::GoodreadsImportRow.outcomes.fetch(:applied))
    goodreads_page(goodreads_book_id: 90_000_001)
    Services::Books::GoodreadsImports::WriteLibrary.expects(:call).with { |import:, **| ![other_import.id, saved_import.id].include?(import.id) }
      .returns(Services::Books::GoodreadsImports::WriteLibrary::Result.new(success?: true, data: {books: 0}, errors: [])).at_least_once

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)
  end

  test "an import with bad data of its own does not keep the others from their books, the lookups or the resume" do
    edition = waiting_edition
    bad = import_waiting_on([edition], user: new_member("bad"))
    bad.rows.update_all(date_added: Date.new(300_000, 1, 1))
    good_member = new_member("good")
    import_waiting_on([edition], user: good_member)
    goodreads_page(goodreads_book_id: 90_000_001)
    Services::Books::GoodreadsImports::RequestLookups.expects(:for_goodreads_id).with(90_000_001)
    Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with(goodreads_book_id: 90_000_001)

    Books::Goodreads::SettleEditionsJob.new.perform(90_000_001)

    assert_equal [edition.reload.book.title], read_titles(good_member)
  end

  test "an error a retry can cure re-raises, so the job is tried again" do
    edition = waiting_edition
    import_waiting_on([edition], user: new_member("deadlock"))
    goodreads_page(goodreads_book_id: 90_000_001)
    Services::Books::GoodreadsImports::SaveSettled.stubs(:call).raises(ActiveRecord::Deadlocked, "deadlock detected")

    assert_raises(ActiveRecord::Deadlocked) { Books::Goodreads::SettleEditionsJob.new.perform(90_000_001) }
  end

  test "resumes imports waiting on this Goodreads id" do
    ::Services::Books::GoodreadsImports::RunImport.expects(:resume_waiting).with(goodreads_book_id: 123)

    Books::Goodreads::SettleEditionsJob.new.perform(123)
  end
end
