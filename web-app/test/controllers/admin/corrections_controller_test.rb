require "test_helper"

module Admin
  class CorrectionsControllerTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
      @admin = users(:admin_user)
      sign_in_as(@admin, stub_auth: true)
    end

    # Reads an attribute off every rendered correction row.
    def row_values(attribute)
      css_select("[data-testid=correction-row]").map { |row| row[attribute] }
    end

    def row_ids
      row_values("data-correction-id").map(&:to_i)
    end

    test "index marks an agent row and hides the filer's email" do
      correction = corrections(:war_and_peace_pending)
      correction.update_columns(source: 1, source_queue: "origin")
      get admin_books_corrections_path

      row = css_select("[data-testid=correction-row][data-correction-id='#{correction.id}']").first
      assert_equal "agent", row["data-source"]
      assert_not_includes row.text, users(:regular_user).email
      assert_includes row_values("data-source"), "reader"
    end

    test "show marks an agent row and hides the filer's email" do
      correction = corrections(:war_and_peace_pending)
      correction.update_columns(source: 1, source_queue: nil)
      get admin_books_correction_path(correction)

      assert_response :success
      assert_not_includes response.body, users(:regular_user).email
      assert_select "[data-testid=correction-source][data-source=agent]"
    end

    test "index defaults to pending" do
      get admin_books_corrections_path

      assert_response :success
      assert_not_empty row_values("data-status")
      assert_equal %w[pending], row_values("data-status").uniq
    end

    test "index filters by status" do
      get admin_books_corrections_path(status: "rejected")

      assert_not_empty row_values("data-status")
      assert_equal %w[rejected], row_values("data-status").uniq
    end

    test "index ignores an unknown status and falls back to pending" do
      get admin_books_corrections_path(status: "nonsense")

      assert_equal %w[pending], row_values("data-status").uniq
    end

    test "index reports counts for every status" do
      get admin_books_corrections_path

      # Scoped to books' correctable types, not Correction.count -- now that a
      # second domain exists (dark_side_pending is a pending Music::Album
      # correction), the unscoped count would include a row this page never
      # shows.
      books_types = Services::Corrections::TypeRegistry.types_for_domain(:books)
      assert_select "[data-testid=status-count-pending]",
        text: Correction.where(status: :pending, correctable_type: books_types).count.to_s
      assert_select "[data-testid=status-count-rejected]",
        text: Correction.where(status: :rejected, correctable_type: books_types).count.to_s
    end

    # Genuinely non-vacuous as of Task 16: fixtures now include a pending
    # Music::Album correction (dark_side_pending) and a pending Games::Game
    # correction (breath_of_the_wild_pending), so this assertion would fail if
    # domain_scope were replaced with ::Correction.all -- before a second
    # correctable domain existed, books was the only kind of row there was to
    # find, and this test could not have caught that regression.
    test "index scopes to this domain's correctable types" do
      get admin_books_corrections_path

      assert_not_empty row_values("data-correctable-type")
      assert_equal ["Books::Book"], row_values("data-correctable-type").uniq
    end

    # The session cookie from setup's sign-in does not carry across -- each
    # domain is a genuinely separate host, so re-authenticating after host! is
    # not optional here the way it would be for a subdomain switch.
    test "index scopes to music's correctable types" do
      host! "dev.thegreatestmusic.org"
      sign_in_as(@admin, stub_auth: true)
      get admin_corrections_path

      assert_not_empty row_values("data-correctable-type")
      assert_equal ["Music::Album"], row_values("data-correctable-type").uniq
    end

    test "index scopes to games' correctable types" do
      host! "dev.thegreatest.games"
      sign_in_as(@admin, stub_auth: true)
      get admin_games_corrections_path

      assert_not_empty row_values("data-correctable-type")
      assert_equal ["Games::Game"], row_values("data-correctable-type").uniq
    end

    test "index searches notes" do
      get admin_books_corrections_path(status: "rejected", q: "watches")

      assert_includes row_ids, corrections(:crime_rejected).id
    end

    test "index excludes corrections whose notes do not match the search" do
      get admin_books_corrections_path(status: "pending", q: "zzzznomatch")

      assert_empty row_ids
    end

    # ?q[]=x arrives as params[:q] == ["x"], not a String. sanitize_sql_like
    # calls .gsub on whatever it's given, so an uncoerced Array raises
    # NoMethodError -- a reachable 500 for any admin who double-submits a
    # search param. Same shape this repo already guards against in
    # Admin::StripeEventsController, Admin::DonationsController and
    # Admin::MembershipsController.
    test "index does not crash when q arrives as an array" do
      get admin_books_corrections_path(status: "pending", q: ["x"])

      assert_response :success
    end

    test "show renders" do
      get admin_books_correction_path(corrections(:war_and_peace_pending))

      assert_response :success
    end

    test "turns away a user with no books access" do
      sign_in_as(users(:games_editor_user), stub_auth: true)
      get admin_books_corrections_path

      assert_response :redirect
    end

    test "apply writes the accepted fields and resolves" do
      correction = corrections(:war_and_peace_pending)

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["first_published_year"], accepted: {first_published_year: "1867"}}

      assert_redirected_to admin_books_correction_path(correction)
      assert_equal 1867, books_books(:war_and_peace).reload.first_published_year
      assert_predicate correction.reload, :resolved?
    end

    # The unticked row still submits its value. Without the checkbox list, this
    # would silently apply the title too.
    test "apply rejects a field whose box was not ticked, even though its input was submitted" do
      correction = corrections(:war_and_peace_pending)

      post apply_admin_books_correction_path(correction),
        params: {
          accepted_fields: ["first_published_year"],
          accepted: {first_published_year: "1867", title: "War & Peace"}
        }

      assert_predicate correction.reload.correction_fields.find_by(field_name: "title"), :rejected?
      assert_equal "War and Peace", books_books(:war_and_peace).reload.title
    end

    test "apply writes the admin's edited value" do
      correction = corrections(:war_and_peace_pending)

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["title"], accepted: {title: "War & Peace, Revised"}}

      assert_equal "War & Peace, Revised", books_books(:war_and_peace).reload.title
    end

    # One input PER ELEMENT, so a multi-element array arrives as a multi-element
    # array and nothing has to be split back apart.
    test "apply writes one array element per submitted input" do
      correction = ::Correction.create!(correctable: books_books(:war_and_peace),
        correction_fields_attributes: [{field_name: "alternate_titles",
                                        old_value: ["Voyna i mir"],
                                        new_value: ["Voyna i mir", "War & Peace"]}])

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["alternate_titles"],
                 accepted: {alternate_titles: ["", "Voyna i mir", "War & Peace"]}}

      assert_equal ["Voyna i mir", "War & Peace"], books_books(:war_and_peace).reload.alternate_titles
    end

    # THE regression test for the comma-joining defect. The review form used to
    # render an array field as ONE comma-joined input and split it back on ",", so
    # a title that legitimately contains a comma was silently torn in two and
    # written to books_books.alternate_titles -- which then feeds the search index.
    #
    # Not a hypothetical: 4 of the 49 alternate_titles proposals in the migrated
    # corpus contain an intra-title comma (corrections 20, 57, 126 and 134 --
    # "Good Night, Mr. Tom", "It's Me, Anna", "Moby Dick; or, The Whale" /
    # "The Whale", "Kim Ji-young, Born 1982"), so roughly 8% of future submissions
    # will be shaped like this. The pre-existing test used "Voyna i mir, War &
    # Peace", which really IS two titles, so it could never see the bug.
    # Posts the ONE-element array deliberately: that is the exact shape the old
    # normalize_accepted split on "," and the exact shape the form used to send
    # for a single-element proposal. Applying it must store the value whole.
    test "apply preserves a comma that belongs inside a single array value" do
      correction = ::Correction.create!(correctable: books_books(:war_and_peace),
        correction_fields_attributes: [{field_name: "alternate_titles",
                                        old_value: [],
                                        new_value: ["Good Night, Mr. Tom"]}])

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["alternate_titles"],
                 accepted: {alternate_titles: ["Good Night, Mr. Tom"]}}

      assert_equal ["Good Night, Mr. Tom"], books_books(:war_and_peace).reload.alternate_titles
    end

    # The always-present blank element the form emits ahead of the list is what
    # makes "remove every row" mean "clear the field" rather than "this field was
    # never accepted" -- without it the browser sends no accepted[<name>] key at
    # all and the applier rejects the row instead of applying it.
    test "apply clears an array field when every input was removed" do
      correction = ::Correction.create!(correctable: books_books(:war_and_peace),
        correction_fields_attributes: [{field_name: "alternate_titles",
                                        old_value: ["Voyna i mir"],
                                        new_value: ["Voyna i mir", "War & Peace"]}])

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["alternate_titles"], accepted: {alternate_titles: [""]}}

      assert_empty books_books(:war_and_peace).reload.alternate_titles
      assert_predicate correction.reload.correction_fields.first, :applied?
    end

    # The review form must render an array proposal as one input per element. A
    # single comma-joined input cannot represent a value containing the separator,
    # which is the defect the test above guards on the write side.
    test "the review form renders one input per array element" do
      correction = ::Correction.create!(correctable: books_books(:war_and_peace),
        correction_fields_attributes: [{field_name: "alternate_titles",
                                        old_value: [],
                                        new_value: ["Good Night, Mr. Tom", "The Whale"]}])

      get admin_books_correction_path(correction)

      inputs = css_select("input[name='accepted[alternate_titles][]'][type=text]")
      assert_equal ["Good Night, Mr. Tom", "The Whale"], inputs.map { |input| input["value"] }

      # ...preceded by the always-present blank element the "clear the field"
      # test above relies on.
      assert_select "input[type=hidden][name='accepted[alternate_titles][]'][value='']"
    end

    test "apply reports validation errors without changing anything" do
      correction = corrections(:war_and_peace_pending)

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["title"], accepted: {title: ""}}

      assert_predicate correction.reload, :pending?
      assert_match(/can't be blank/, flash[:alert])
    end

    test "reject stores the reason and does not touch the record" do
      correction = corrections(:war_and_peace_pending)

      post reject_admin_books_correction_path(correction), params: {resolution_notes: "Not supported by any source"}

      correction.reload
      assert_predicate correction, :rejected?
      assert_equal "Not supported by any source", correction.resolution_notes
      assert_equal 1869, books_books(:war_and_peace).reload.first_published_year
      assert correction.correction_fields.all?(&:rejected?)
    end

    # A stale show page -- bfcache, or a second tab left open on a correction
    # somebody has since applied -- still renders the Reject button. Before the
    # pending? guard, clicking it flipped the correction to `rejected` AND
    # update_all rewrote its `applied` field rows to `rejected`, while the record
    # kept every value the apply had written. The audit trail then claimed nothing
    # had been applied, which is the one thing it exists to be right about.
    test "reject refuses a correction that is already resolved and leaves the audit trail alone" do
      correction = corrections(:crime_resolved)

      post reject_admin_books_correction_path(correction), params: {resolution_notes: "from a stale tab"}

      correction.reload
      assert_predicate correction, :resolved?
      assert_predicate correction_fields(:crime_subtitle_applied).reload, :applied?
      assert_nil correction.resolution_notes
      assert_redirected_to admin_books_correction_path(correction)
      assert_match(/already been resolved or rejected/, flash[:alert])
    end

    test "resolve refuses a correction that is already rejected" do
      correction = corrections(:crime_rejected)

      post resolve_admin_books_correction_path(correction), params: {resolution_notes: "from a stale tab"}

      correction.reload
      assert_predicate correction, :rejected?
      assert_equal "Spam.", correction.resolution_notes
      assert_redirected_to admin_books_correction_path(correction)
      assert_match(/already been resolved or rejected/, flash[:alert])
    end

    test "resolve closes a notes-only correction fixed by hand" do
      correction = corrections(:war_and_peace_notes_only)

      post resolve_admin_books_correction_path(correction)

      assert_predicate correction.reload, :resolved?
      assert_equal @admin, correction.resolved_by
    end

    test "index lists needs_human corrections under their own tab" do
      get admin_books_corrections_path(status: "needs_human")

      assert_response :success
      assert_includes row_ids, corrections(:war_and_peace_needs_human).id
      assert_equal %w[needs_human], row_values("data-status").uniq
    end

    test "show renders a needs_human correction" do
      get admin_books_correction_path(corrections(:war_and_peace_needs_human))

      assert_response :success
    end

    test "resolve rejects every proposed field that was still pending" do
      correction = corrections(:war_and_peace_pending)

      post resolve_admin_books_correction_path(correction)

      assert_predicate correction.reload, :resolved?
      assert correction.correction_fields.all?(&:rejected?)
    end

    test "resolve on a needs_human correction without a note keeps the skip reason" do
      correction = corrections(:war_and_peace_needs_human)

      post resolve_admin_books_correction_path(correction)

      correction.reload
      assert_predicate correction, :resolved?
      assert_equal "No tool can change a cover.", correction.resolution_notes
    end

    test "apply works on a needs_human correction" do
      correction = corrections(:war_and_peace_needs_human)
      correction.correction_fields.create!(field_name: "first_published_year", old_value: 1869, new_value: 1867)

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["first_published_year"], accepted: {first_published_year: "1867"}}

      assert_predicate correction.reload, :resolved?
      assert_equal 1867, books_books(:war_and_peace).reload.first_published_year
    end

    test "reject works on a needs_human correction" do
      correction = corrections(:war_and_peace_needs_human)

      post reject_admin_books_correction_path(correction), params: {resolution_notes: "Not doing covers"}

      correction.reload
      assert_predicate correction, :rejected?
      assert_equal "Not doing covers", correction.resolution_notes
    end

    test "resolve refuses a correction that is already resolved" do
      correction = corrections(:crime_resolved)

      post resolve_admin_books_correction_path(correction)

      assert_predicate correction.reload, :resolved?
      assert_redirected_to admin_books_correction_path(correction)
      assert_match(/Could not resolve/, flash[:alert])
    end

    test "bulk reject closes several at once" do
      ids = [corrections(:war_and_peace_pending).id, corrections(:war_and_peace_notes_only).id]

      Correction.where(id: ids).update_all(lease_token: "tok", lease_expires_at: 10.minutes.from_now)

      post bulk_reject_admin_books_corrections_path, params: {correction_ids: ids}

      rows = Correction.where(id: ids)
      assert_equal %w[rejected rejected], rows.map(&:status)
      assert_equal [nil, nil], rows.map(&:lease_token)
      assert_equal [nil, nil], rows.map(&:lease_expires_at)
    end

    # books_books(:got) IS the current (books) domain, so this only proves that
    # an id with no matching row in the scope (999_999) does not raise -- the
    # real cross-domain proof is the test below.
    test "bulk reject tolerates an id with no matching row" do
      other = Correction.create!(correctable: books_books(:got), notes: "x")
      post bulk_reject_admin_books_corrections_path, params: {correction_ids: [other.id, 999_999]}

      assert_predicate other.reload, :rejected?
    end

    # THE cross-domain exclusion test: a Music::Album correction id, submitted
    # to bulk_reject from the BOOKS admin. bulk_reject is a mass-write endpoint
    # driven entirely by params[:correction_ids] with no set_correction
    # before_action to catch a wrong id first -- domain_scope is the only thing
    # standing between "select all pending" on one domain's queue and rejecting
    # another domain's row it never rendered. Before Task 16 wired a second
    # correctable domain, this could not be written: every Correction in the
    # test database was a Books::Book correction, so even `::Correction.all`
    # in place of domain_scope would have passed.
    test "bulk reject does not touch a correction from another domain" do
      other = corrections(:dark_side_pending)

      post bulk_reject_admin_books_corrections_path, params: {correction_ids: [other.id]}

      assert_predicate other.reload, :pending?
    end

    # games_editor_user has no DomainRole for books at all, so
    # authenticate_admin! (which runs before require_domain_write!) redirects
    # first -- this proves domain access is required, not that write access is.
    # The "view access but no write access" tests below are what exercise
    # require_domain_write! itself.
    test "a domain user without write access cannot apply" do
      sign_in_as(users(:games_editor_user), stub_auth: true)
      correction = corrections(:war_and_peace_pending)

      post apply_admin_books_correction_path(correction), params: {accepted: {}}

      assert_response :redirect
      assert_predicate correction.reload, :pending?
    end

    # books_viewer_user has a books DomainRole at viewer level, so it clears
    # authenticate_admin! (can_access_domain?) and reaches require_domain_write!,
    # which viewer permission fails (can_write_in_domain? is editor|moderator|
    # admin only). Without require_domain_write! on :apply, this would 200 and
    # write the field.
    test "a domain viewer (read access, no write) cannot apply" do
      sign_in_as(users(:books_viewer_user), stub_auth: true)
      correction = corrections(:war_and_peace_pending)

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["first_published_year"], accepted: {first_published_year: "1867"}}

      assert_response :redirect
      assert_predicate correction.reload, :pending?
      assert_equal 1869, books_books(:war_and_peace).reload.first_published_year
    end

    test "a domain viewer (read access, no write) cannot reject" do
      sign_in_as(users(:books_viewer_user), stub_auth: true)
      correction = corrections(:war_and_peace_pending)

      post reject_admin_books_correction_path(correction), params: {resolution_notes: "no"}

      assert_response :redirect
      assert_predicate correction.reload, :pending?
      assert_nil correction.resolution_notes
    end

    test "a domain viewer (read access, no write) cannot resolve" do
      sign_in_as(users(:books_viewer_user), stub_auth: true)
      correction = corrections(:war_and_peace_notes_only)

      post resolve_admin_books_correction_path(correction)

      assert_response :redirect
      assert_predicate correction.reload, :pending?
      assert_nil correction.resolved_by
    end

    # bulk_reject has no before_action :set_correction (it works on a set of
    # ids, not params[:id]), which makes its require_domain_write! guard the
    # easiest of the four to lose by accident.
    test "a domain viewer (read access, no write) cannot bulk reject" do
      sign_in_as(users(:books_viewer_user), stub_auth: true)
      correction = corrections(:war_and_peace_pending)

      post bulk_reject_admin_books_corrections_path, params: {correction_ids: [correction.id]}

      assert_response :redirect
      assert_predicate correction.reload, :pending?
    end

    # A crafted request can send accepted=foo (a plain String) instead of the
    # nested accepted[field]=... shape the form always sends. .permit! is not
    # defined on String -- without the is_a?(ActionController::Parameters)
    # guard in accepted_params, this is a reachable 500 in the admin.
    test "apply does not crash when accepted arrives as a plain string" do
      correction = corrections(:war_and_peace_pending)

      post apply_admin_books_correction_path(correction),
        params: {accepted_fields: ["title"], accepted: "not-a-hash"}

      assert_response :redirect
      assert_equal "War and Peace", books_books(:war_and_peace).reload.title
    end
  end
end
