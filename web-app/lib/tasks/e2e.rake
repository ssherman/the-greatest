# Marker on every row e2e:import_finder_seed/e2e:import_finder_cleanup own. The
# spec finds its rows by id (printed by the seed) and the cleanup finds them
# by this marker.
IMPORT_FINDER_MARKER = "E2E import finder audit seed"

# The placeholder author e2e:reject_link_seed owns, found by name. The QID is
# the Wikidata sandbox item, so a stray row names nobody real.
REJECT_LINK_AUTHOR = "E2E Reject Link Seed"
REJECT_LINK_QID = "Q4115189"
REJECT_LINK_URL = "https://en.wikipedia.org/wiki/Wikipedia:Sandbox"

# The provisional book and author e2e:provisional_seed owns, found by title and name.
PROVISIONAL_BOOK_TITLE = "E2E Provisional Seed"
PROVISIONAL_AUTHOR_NAME = "E2E Provisional Seed Author"

# The book e2e:fact_check_seed owns, found by title.
FACT_CHECK_BOOK_TITLE = "E2E Fact Check Book"

# The seed edition, book and author e2e:goodreads_import_seed owns. The id is
# far above any real Goodreads id in the dev data.
GOODREADS_SEED_ID = 999_000_001
GOODREADS_SEED_TITLE = "E2E Goodreads Import Seed"
GOODREADS_SEED_AUTHOR = "E2E Goodreads Import Author"
# The second book of the running import e2e:goodreads_import_running_seed makes.
GOODREADS_SECOND_SEED_ID = 999_000_003
GOODREADS_SECOND_SEED_TITLE = "E2E Goodreads Import Second"
# The filename of e2e/fixtures/goodreads_export.csv, as the upload stores it.
E2E_GOODREADS_FIXTURE = "goodreads_export.csv"

# The rows e2e:book_submissions_seed owns, found by this title prefix. The hit
# book carries a Goodreads id far above any real one, so typing its link in the
# dialog finds it at the instant check and nothing is ever submitted.
BOOK_SUBMISSION_MARKER = "E2E Book Submission"
BOOK_SUBMISSION_HIT_TITLE = "E2E Book Submission Hit"
BOOK_SUBMISSION_HIT_GOODREADS_ID = 999_000_002
BOOK_SUBMISSION_AUTHOR = "E2E Book Submission Author"

namespace :e2e do
  # One value from e2e/.env. Read from the file rather than ENV because these
  # tasks run from a shell that has not loaded that file, and dotenv only loads
  # web-app/.env.
  def playwright_env(key)
    env_file = Rails.root.join("e2e", ".env")
    abort "Missing #{env_file}. Copy e2e/.env.example and fill it in." unless File.exist?(env_file)

    value = File.readlines(env_file)
      .grep(/\A#{key}=/)
      .first
      &.split("=", 2)
      &.last
      &.strip
      &.delete_prefix('"')
      &.delete_suffix('"')

    abort "#{key} not set in #{env_file}" if value.blank?
    value
  end

  def playwright_email = playwright_env("PLAYWRIGHT_ADMIN_EMAIL")

  # The seed project runs these tasks from Playwright, whose config loads
  # e2e/.env into the process env, so the value is normally already there.
  # The file fallback keeps `bin/rails e2e:prepare` usable from a bare shell.
  def playwright_email_for(key)
    ENV[key].presence || playwright_env(key)
  end

  desc "Rebuild everything the Playwright suite needs from the three e2e accounts (roles, membership, reviews, lists, Stripe plans, rate limiter, manifest). Idempotent; the `seed` project runs it on every yarn test:e2e"
  task prepare: :environment do
    result = Services::E2e::Prepare.call(
      emails: {
        admin: playwright_email_for("PLAYWRIGHT_ADMIN_EMAIL"),
        user: playwright_email_for("PLAYWRIGHT_USER_EMAIL"),
        member: playwright_email_for("PLAYWRIGHT_MEMBER_EMAIL")
      },
      manifest_path: Rails.root.join("e2e", ".auth", "seed.json"),
      log: ->(line) { puts line }
    )
    abort result.errors.join("\n") unless result.success?
  end

  desc "Clear the per-IP rate limiter; e2e/tests/books/contact.spec.ts runs this before its tests so a rerun within the hour passes"
  task rate_limit_reset: :environment do
    Rails.application.config.x.rate_limit_store.clear
    puts "rate limiter cleared"
  end

  desc "Seed one match decision and one duplicate pair for e2e/tests/books/admin/import-finder-audit.spec.ts (E2E_BOOK_A, E2E_BOOK_B override the slugs)"
  task import_finder_seed: :environment do
    # Exactly what the spec drives: one needs-review decision (unmatched, with
    # the created record set and one local candidate, so the show page offers
    # "Merge into candidate 1") and one pending pair between the same two
    # books. Idempotent: a second run resets the rows the spec reviewed and
    # dismissed instead of adding more. Prints one JSON line with the ids.
    book_a = Books::Book.find_by!(slug: ENV.fetch("E2E_BOOK_A", "headlong-hall"))
    book_b = Books::Book.find_by!(slug: ENV.fetch("E2E_BOOK_B", "war-and-peace"))
    a, b = [book_a.id, book_b.id].minmax

    pair = DuplicateCandidate.find_or_initialize_by(item_type: "Books::Book", item_a_id: a, item_b_id: b)
    if pair.persisted? && pair.evidence.to_h["reason"] != IMPORT_FINDER_MARKER
      abort "A real duplicate_candidates row already exists for #{book_a.slug} + #{book_b.slug} (##{pair.id}); " \
        "pick other books with E2E_BOOK_A / E2E_BOOK_B."
    end

    decision = MatchDecision.find_or_initialize_by(finder: "DataImporters::Books::Book::Finder", reason: IMPORT_FINDER_MARKER)
    candidate = DataImporters::Candidate.new(
      record: book_b, sources: [:opensearch], scores: {opensearch: 7.5},
      evidence: {title: book_b.title, creators: book_b.authors.map(&:name), year: book_b.first_published_year}
    )
    decision.assign_attributes(
      record: book_a, subject: nil, outcome: :unmatched, confidence: :low, decided_by: :ai, verify: false,
      query: {"title" => book_a.title, "author_names" => book_a.authors.map(&:name), "year" => book_a.first_published_year},
      candidates: [candidate.snapshot], selected_index: nil, sources_failed: [],
      needs_review: true, reviewed_at: nil, reviewed_by: nil, review_note: nil, created_at: Time.current,
      lease_expires_at: nil, lease_token: nil, claimed_by: nil, claims: 0,
      needs_human_at: nil, needs_human_reason: nil
    )
    # E2E_NEEDS_HUMAN=1 seeds the decision as one the agents handed to a person.
    if ENV["E2E_NEEDS_HUMAN"] == "1"
      decision.assign_attributes(needs_human_at: Time.current, needs_human_reason: "E2E: two people share this name")
    end
    decision.save!

    pair.assign_attributes(
      source: :bulk_verify, status: :pending, evidence: {"reason" => IMPORT_FINDER_MARKER}, occurrences: 1,
      match_decision: decision, resolved_at: nil, resolved_by: nil, resolution_note: nil, created_at: Time.current,
      lease_expires_at: nil, lease_token: nil, claimed_by: nil, claims: 0,
      needs_human_at: nil, needs_human_reason: nil
    )
    # E2E_PAIR_NEEDS_HUMAN=1 seeds the pair as one the agents handed to a person.
    if ENV["E2E_PAIR_NEEDS_HUMAN"] == "1"
      pair.assign_attributes(needs_human_at: Time.current, needs_human_reason: "E2E: the merge keeps being refused")
    end
    pair.save!

    puts({decision_id: decision.id, pair_id: pair.id}.to_json)
  end

  desc "Remove the rows e2e:import_finder_seed created"
  task import_finder_cleanup: :environment do
    pairs = DuplicateCandidate.where("evidence->>'reason' = ?", IMPORT_FINDER_MARKER).to_a
    decisions = MatchDecision.where(reason: IMPORT_FINDER_MARKER).to_a
    pairs.each(&:destroy!)
    decisions.each(&:destroy!)
    puts "removed #{pairs.size} pair(s) and #{decisions.size} decision(s)"
  end

  desc "Seed one proposed relink verdict for e2e/tests/books/admin/repair-verdicts.spec.ts (E2E_BOOK_A, E2E_BOOK_B override the slugs)"
  task repair_verdicts_seed: :environment do
    # A verdict names records by id only; rejecting it (what the spec does)
    # changes no catalog data, and approving would not either until an apply
    # run. Idempotent: resets the one e2e verdict.
    from = Books::Book.find_by!(slug: ENV.fetch("E2E_BOOK_A", "headlong-hall"))
    to = Books::Book.find_by!(slug: ENV.fetch("E2E_BOOK_B", "war-and-peace"))
    verdict = Books::RepairVerdict.find_or_initialize_by(kind: :relink, subject_key: "e2e:relink")
    verdict.update!(status: :proposed, decided_by: :ai, confidence: :high, reason: "E2E repair verdicts spec",
      decided_by_user_id: nil, reviewed_at: nil, applied_at: nil, error: nil,
      payload: {user_id: 0, from_book_id: from.id, to_book_id: to.id, goodreads_book_id: 0, rows: []})
    # A re-import match for the correction step. Its edition id names no edition, so an apply run reports it as
    # gone and changes nothing.
    match = Books::RepairVerdict.find_or_initialize_by(kind: :reimport_match, subject_key: "e2e:reimport_match")
    match.update!(status: :proposed, decided_by: :ai, confidence: :medium, reason: "E2E repair verdicts spec",
      decided_by_user_id: nil, reviewed_at: nil, applied_at: nil, error: nil,
      payload: {goodreads_edition_id: 0, outcome: "matched", book_id: from.id, candidate_book_ids: [from.id, to.id]})
    puts({verdict_id: verdict.id, match_verdict_id: match.id, right_book_id: to.id}.to_json)
  end

  desc "Remove the verdicts e2e:repair_verdicts_seed created"
  task repair_verdicts_cleanup: :environment do
    puts "removed #{Books::RepairVerdict.where("subject_key LIKE 'e2e:%'").delete_all} verdict(s)"
  end

  desc "Seed a duplicate pair naming a mixed book for e2e/tests/books/admin/duplicates-rebuilding.spec.ts"
  task rebuilding_pair_seed: :environment do
    # Two throwaway books, so the mixed verdict never names a real one: an apply run in development could only
    # delete the throwaway. Idempotent: resets the pair to pending and the verdict to approved.
    mixed = Books::Book.find_or_create_by!(title: "E2E Rebuilding Mixed Book")
    other = Books::Book.find_or_create_by!(title: "E2E Rebuilding Other Book")
    a, b = [mixed.id, other.id].minmax
    pair = DuplicateCandidate.find_or_initialize_by(item_type: "Books::Book", item_a_id: a, item_b_id: b)
    pair.update!(source: :human, status: :pending, resolved_at: nil, resolved_by: nil, resolved_via: nil,
      resolution_note: nil, evidence: {"reason" => "E2E rebuilding spec"})
    verdict = Books::RepairVerdict.find_or_initialize_by(kind: :reimport_mixed, subject_key: "e2e:rebuilding_mixed")
    verdict.update!(status: :approved, decided_by: :rule, reason: "E2E rebuilding spec", applied_at: nil,
      superseded_at: nil, reviewed_at: nil, error: nil, payload: {book_id: mixed.id})
    puts({pair_id: pair.id}.to_json)
  end

  desc "Remove what e2e:rebuilding_pair_seed created"
  task rebuilding_pair_cleanup: :environment do
    books = Books::Book.where(title: ["E2E Rebuilding Mixed Book", "E2E Rebuilding Other Book"]).to_a
    ids = books.map(&:id)
    pairs = DuplicateCandidate.where(item_type: "Books::Book").where("item_a_id IN (:ids) OR item_b_id IN (:ids)", ids: ids)
    removed = {pairs: pairs.count, verdicts: Books::RepairVerdict.where(subject_key: "e2e:rebuilding_mixed").count, books: books.size}
    pairs.each(&:destroy!)
    Books::RepairVerdict.where(subject_key: "e2e:rebuilding_mixed").each(&:destroy!)
    books.each(&:destroy!)
    puts "removed #{removed.to_json}"
  end

  desc "Seed a placeholder author with one matched Wikidata link for e2e/tests/books/admin/reject-link.spec.ts"
  task reject_link_seed: :environment do
    # A placeholder (exclude_from_rankings), so the Wikidata run the reject
    # queues skips it without calling Wikidata, VIAF or a model. Idempotent:
    # a rerun resets the author's link rows and its decision.
    author = Books::Author.find_or_initialize_by(name: REJECT_LINK_AUTHOR)
    author.update!(exclude_from_rankings: true, birth_year: 1901)
    author.identifiers.each(&:destroy!)
    author.external_links.each(&:destroy!)
    author.enrichments.each(&:destroy!)
    MatchDecision.where(subject: author).each(&:destroy!)

    author.identifiers.create!(identifier_type: :books_author_wikidata_qid, value: REJECT_LINK_QID, source: :wikidata)
    author.external_links.create!(url: REJECT_LINK_URL, name: "Wikipedia", source: :wikipedia, link_category: :information)
    decision = MatchDecision.create!(
      finder: "Services::Books::Authors::ResolveWikidata", subject: author, record: nil, outcome: :matched,
      confidence: :medium, decided_by: :ai, verify: false, needs_review: true, reason: "E2E reject link seed",
      query: {"name" => author.name},
      candidates: [{"record_type" => nil, "record_id" => nil, "external_source" => "wikidata", "external_key" => REJECT_LINK_QID,
                    "sources" => ["name_search"], "scores" => {}, "evidence" => {"external_title" => "Wikidata Sandbox"}}],
      selected_index: 1
    )
    author.enrichments.create!(
      kind: "books.author_wikidata", provider: "wikidata", outcome: :applied, reason: "matched #{REJECT_LINK_QID}",
      recognized: true, match_decision: decision, facts: {
        "wikidata_qid" => {"value" => REJECT_LINK_QID, "applied" => true, "reason" => "filled"},
        "birth_year" => {"value" => 1901, "applied" => true, "reason" => "filled"},
        "wikipedia" => {"value" => REJECT_LINK_URL, "applied" => true, "reason" => "linked"}
      }
    )

    puts({decision_id: decision.id, author_id: author.id}.to_json)
  end

  desc "Print the e2e:reject_link_seed author's link state as JSON"
  task reject_link_state: :environment do
    author = Books::Author.find_by!(name: REJECT_LINK_AUTHOR)
    puts({
      wikidata_qids: author.identifiers.where(identifier_type: :books_author_wikidata_qid).pluck(:value),
      birth_year: author.birth_year,
      links: author.external_links.pluck(:url)
    }.to_json)
  end

  desc "Remove the author e2e:reject_link_seed created, with its decisions"
  task reject_link_cleanup: :environment do
    author = Books::Author.find_by(name: REJECT_LINK_AUTHOR)
    decisions = author ? MatchDecision.where(subject: author).to_a : []
    decisions.each(&:destroy!)
    author&.destroy!
    puts "removed #{author ? 1 : 0} author and #{decisions.size} decision(s)"
  end

  desc "Seed a provisional book and author for e2e/tests/books/provisional.spec.ts"
  task provisional_seed: :environment do
    # Idempotent: a rerun finds both rows and re-flags them.
    author = Books::Author.find_or_initialize_by(name: PROVISIONAL_AUTHOR_NAME)
    author.update!(provisional: true, exclude_from_rankings: true)
    book = Books::Book.find_or_initialize_by(title: PROVISIONAL_BOOK_TITLE)
    book.update!(provisional: true)
    Books::BookAuthor.find_or_create_by!(book: book, author: author) { |credit| credit.role = :author }

    puts({book_slug: book.slug, author_slug: author.slug}.to_json)
  end

  desc "Remove the rows e2e:provisional_seed created"
  task provisional_cleanup: :environment do
    book = Books::Book.find_by(title: PROVISIONAL_BOOK_TITLE)
    author = Books::Author.find_by(name: PROVISIONAL_AUTHOR_NAME)
    book&.destroy!
    author&.destroy!
    puts "removed #{[book, author].compact.size} row(s)"
  end

  desc "Seed a book with one written fact-check line for e2e/tests/books/admin/fact-check-changes.spec.ts"
  task fact_check_seed: :environment do
    book = Books::Book.find_or_initialize_by(title: FACT_CHECK_BOOK_TITLE)
    book.update!(first_published_year: 1967)
    book.human_set_fields.delete_all
    book.enrichments.where(kind: "books.fact_check").destroy_all
    book.enrichment_requests.where(kind: "books.fact_check").delete_all
    request = book.enrichment_requests.create!(kind: "books.fact_check", reason: "missing", status: :done)
    row = book.enrichments.create!(
      kind: "books.fact_check", mode: :agent, provider: "agent", outcome: :applied, recognized: true,
      facts: {"first_published_year" => {"old" => 1971, "value" => 1967, "verdict" => "corrected", "confidence" => "high",
                                         "sources" => ["https://example.org/first-edition"], "applied" => true, "reason" => "corrected"},
              "subtitle" => {"old" => nil, "value" => "A Held Subtitle", "verdict" => "corrected", "confidence" => "medium",
                             "sources" => ["https://example.org/held"], "applied" => false, "reason" => "held"},
              "queue_request_id" => {"value" => request.id, "applied" => false, "reason" => "input"}}
    )
    puts({book_id: book.id, enrichment_id: row.id, request_id: request.id}.to_json)
  end

  desc "Print the year of the book e2e:fact_check_seed made"
  task fact_check_state: :environment do
    puts({first_published_year: Books::Book.find_by!(title: FACT_CHECK_BOOK_TITLE).first_published_year}.to_json)
  end

  desc "Remove the book e2e:fact_check_seed created"
  task fact_check_cleanup: :environment do
    book = Books::Book.find_by(title: FACT_CHECK_BOOK_TITLE)
    book&.destroy!
    puts "removed #{book ? 1 : 0} book(s)"
  end

  desc "Remove the lists e2e/tests/books/admin/list-wizard.spec.ts created (name prefix only)"
  task list_wizard_cleanup: :environment do
    removed = 0
    Books::List.where("name LIKE ?", "E2E Wizard List %").find_each do |list|
      list.destroy!
      removed += 1
    end
    puts "removed #{removed} list(s)"
  end

  desc "Seed a finished Goodreads import with one provisional book for the Playwright admin " \
    "(E2E_GOODREADS_EMAIL overrides the account). Idempotent."
  task goodreads_import_seed: :environment do
    user = User.find_by!(email: ENV.fetch("E2E_GOODREADS_EMAIL") { playwright_email })
    author = Books::Author.find_or_create_by!(name: GOODREADS_SEED_AUTHOR) { |a| a.provisional = true }
    book = Books::Book.find_by(title: GOODREADS_SEED_TITLE) || Books::Book.create!(title: GOODREADS_SEED_TITLE, provisional: true)
    Books::BookAuthor.find_or_create_by!(book: book, author: author) { |book_author| book_author.position = 1 }
    signature = Books::Goodreads::ExportRow.signature(GOODREADS_SEED_TITLE, GOODREADS_SEED_AUTHOR)
    edition = Books::GoodreadsEdition.find_or_create_by!(goodreads_book_id: GOODREADS_SEED_ID, signature: signature) do |e|
      e.assign_attributes(title: GOODREADS_SEED_TITLE, primary_author: GOODREADS_SEED_AUTHOR)
    end
    edition.update!(book: book, resolution: :created, verification: :verified, resolved_at: edition.resolved_at || Time.current)
    import = Books::GoodreadsImport.joins(:rows).where(user: user, status: :complete, review_status: :pending)
      .find_by(books_goodreads_import_rows: {goodreads_edition_id: edition.id})
    import ||= user.goodreads_imports.create!(status: :complete, rows_count: 1, editions_count: 1, created_count: 1,
      started_at: Time.current, finished_at: Time.current).tap do |created|
      created.rows.create!(row_number: 1, goodreads_edition: edition, outcome: :applied, exclusive_shelf: "to-read",
        raw: {"Book Id" => GOODREADS_SEED_ID.to_s, "Title" => GOODREADS_SEED_TITLE, "Author" => GOODREADS_SEED_AUTHOR})
      [book, author].each { |record| created.records.create!(record: record, action: :created) }
    end
    puts({import_id: import.id, book_id: book.id}.to_json)
  end

  def goodreads_seed_list(user)
    Services::UserLists::EnsureDefaults.call(user: user, domain: :books, existing: Books::UserList.where(user: user).to_a)
      .find { |list| list.is_a?(Books::UserList) && list.want_to_read? }
  end

  def goodreads_seed_edition(id, title)
    author = Books::Author.find_or_create_by!(name: GOODREADS_SEED_AUTHOR) { |a| a.provisional = true }
    book = Books::Book.find_by(title: title) || Books::Book.create!(title: title, provisional: true)
    Books::BookAuthor.find_or_create_by!(book: book, author: author) { |book_author| book_author.position = 1 }
    Books::GoodreadsEdition.find_or_create_by!(goodreads_book_id: id,
      signature: Books::Goodreads::ExportRow.signature(title, GOODREADS_SEED_AUTHOR)) do |edition|
      edition.assign_attributes(title: title, primary_author: GOODREADS_SEED_AUTHOR, book: book, resolution: :created,
        verification: :verified, resolved_at: Time.current)
    end
  end

  desc "Seed a running import of four rows, one of them done, for the Goodreads import progress page. No worker runs it; " \
    "e2e:goodreads_import_step moves it. Prints the id as JSON"
  task goodreads_import_running_seed: :environment do
    user = User.find_by!(email: ENV.fetch("E2E_GOODREADS_EMAIL") { playwright_email })
    first = goodreads_seed_edition(GOODREADS_SEED_ID, GOODREADS_SEED_TITLE)
    second = goodreads_seed_edition(GOODREADS_SECOND_SEED_ID, GOODREADS_SECOND_SEED_TITLE)
    import = user.goodreads_imports.create!(status: :resolving, total_rows: 4, rows_count: 4, started_at: Time.current)
    import.rows.create!(row_number: 1, goodreads_edition: first, outcome: :applied, exclusive_shelf: "to-read", rating: 4)
    goodreads_seed_list(user).user_list_items.find_or_create_by!(listable: first.book)
    import.rows.create!(row_number: 2, goodreads_edition: second, exclusive_shelf: "to-read")
    import.rows.create!(row_number: 3, raw: {"Title" => "E2E Nowhere", "Author" => "E2E No One"})
    import.rows.create!(row_number: 4, raw: {"Title" => "E2E Silent"})
    puts({import_id: import.id}.to_json)
  end

  desc "Finish the next row of the running E2E import, or with [all] every row and the import itself"
  task :goodreads_import_step, [:how_far] => :environment do |_task, args|
    edition_ids = Books::GoodreadsEdition.where(goodreads_book_id: GOODREADS_SECOND_SEED_ID).select(:id)
    import = Books::GoodreadsImport.in_progress.find_by!(id: Books::GoodreadsImportRow.where(goodreads_edition_id: edition_ids).select(:import_id))
    rows = import.rows.pending.order(:row_number)
    ((args[:how_far] == "all") ? rows.to_a : rows.first(1)).each do |row|
      row.update!(outcome: row.goodreads_edition_id ? :applied : :parked)
      goodreads_seed_list(import.user).user_list_items.find_or_create_by!(listable: row.goodreads_edition.book) if row.applied?
    end
    import.update!(status: :complete, finished_at: Time.current) if args[:how_far] == "all"
    puts "#{import.rows.where.not(outcome: :pending).count} of #{import.total}"
  end

  desc "Remove what the e2e:goodreads_import seeds and the Goodreads import E2E upload created"
  task goodreads_import_cleanup: :environment do
    edition_ids = Books::GoodreadsEdition.where(goodreads_book_id: [GOODREADS_SEED_ID, GOODREADS_SECOND_SEED_ID]).pluck(:id)
    named = Books::GoodreadsImport.where(id: Books::GoodreadsImportRow.where(goodreads_edition_id: edition_ids).select(:import_id))
    # An upload no worker parsed has no rows yet; it is found by the
    # fixture's filename on the Playwright account.
    user = User.find_by(email: ENV.fetch("E2E_GOODREADS_EMAIL") { playwright_email })
    unparsed = user ? user.goodreads_imports.joins(file_attachment: :blob)
      .where(active_storage_blobs: {filename: E2E_GOODREADS_FIXTURE}) : Books::GoodreadsImport.none
    Books::GoodreadsImport.where(id: named.select(:id)).or(Books::GoodreadsImport.where(id: unparsed.select(:id))).find_each do |import|
      # A worker may have run the upload: take back what it wrote first.
      if import.member? && !import.review_rejected? && !import.in_progress?
        Services::Books::GoodreadsImports::Revert.call(import: import, reviewer: import.user)
      end
      import.file.purge if import.file.attached?
      import.destroy!
    end
    Books::GoodreadsEdition.where(id: edition_ids).find_each(&:destroy!)
    Books::Book.where(title: [GOODREADS_SEED_TITLE, GOODREADS_SECOND_SEED_TITLE]).find_each(&:destroy!)
    Books::Author.where(name: GOODREADS_SEED_AUTHOR).find_each(&:destroy!)
    puts "cleaned up the Goodreads import E2E records"
  end

  desc "Seed a looking_up row, a needs_details row, an added row with a provisional book and a findable " \
    "book on the Playwright user's Books Favorites list. Prints the ids as JSON. Idempotent. " \
    "(E2E_BOOK_SUBMISSIONS_EMAIL overrides the account.)"
  task book_submissions_seed: :environment do
    user = User.find_by!(email: ENV.fetch("E2E_BOOK_SUBMISSIONS_EMAIL") { playwright_email })
    list = Books::UserList.find_by!(user: user, list_type: :favorites)
    author = Books::Author.find_or_create_by!(name: BOOK_SUBMISSION_AUTHOR) { |a| a.provisional = true }

    book_for = lambda do |title, provisional:|
      book = Books::Book.find_by(title: title) || Books::Book.create!(title: title, provisional: provisional)
      book.update!(provisional: provisional)
      Books::BookAuthor.find_or_create_by!(book: book, author: author) { |credit| credit.position = 1 }
      book
    end

    hit = book_for.call(BOOK_SUBMISSION_HIT_TITLE, provisional: false)
    Identifier.find_or_create_by!(identifiable: hit, identifier_type: :books_work_goodreads_id,
      value: BOOK_SUBMISSION_HIT_GOODREADS_ID.to_s, source: :open_library)
    added_book = book_for.call("#{BOOK_SUBMISSION_MARKER} Added", provisional: true)
    list.user_list_items.find_or_create_by!(listable: added_book)

    row = lambda do |title, number, attrs|
      submission = Books::BookSubmission.find_or_initialize_by(user: user, resolved_title: title)
      submission.update!({
        user_list: list, input_method: :goodreads, goodreads_book_id: 999_000_100 + number,
        raw_input: "https://www.goodreads.com/book/show/#{999_000_100 + number}",
        fingerprint: "e2e-book-submission-#{number}", dismissed_at: nil, announced_at: nil, book: nil
      }.merge(attrs))
      submission
    end
    looking = row.call("#{BOOK_SUBMISSION_MARKER} Looking Up", 1, status: :looking_up)
    stuck = row.call("#{BOOK_SUBMISSION_MARKER} Needs Details", 2, status: :needs_details)
    added = row.call("#{BOOK_SUBMISSION_MARKER} Added", 3, status: :added, review_status: :pending,
      book: added_book, created_book: true, announced_at: Time.current)

    puts({list_id: list.id, hit_title: hit.title, hit_goodreads_id: BOOK_SUBMISSION_HIT_GOODREADS_ID,
          hit_book_id: hit.id, looking_up_id: looking.id, needs_details_id: stuck.id, added_id: added.id,
          added_book_id: added_book.id}.to_json)
  end

  desc "Remove what e2e:book_submissions_seed and the book-submission E2E spec created"
  task book_submissions_cleanup: :environment do
    submissions = Books::BookSubmission.where("resolved_title LIKE ?", "#{BOOK_SUBMISSION_MARKER}%")
    books = Books::Book.where("title LIKE ?", "#{BOOK_SUBMISSION_MARKER}%")
    UserListItem.where(listable_type: "Books::Book", listable_id: books.select(:id)).find_each(&:destroy!)
    removed = submissions.count
    submissions.find_each(&:destroy!)
    Identifier.where(identifier_type: :books_work_goodreads_id, value: BOOK_SUBMISSION_HIT_GOODREADS_ID.to_s).find_each(&:destroy!)
    books.find_each(&:destroy!)
    Books::Author.where(name: BOOK_SUBMISSION_AUTHOR).find_each(&:destroy!)
    puts "removed #{removed} submission(s)"
  end
end
