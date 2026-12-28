require "test_helper"

module Services
  module Corrections
    class ApplierTest < ActiveSupport::TestCase
      include ActiveSupport::Testing::TimeHelpers

      setup do
        @correction = corrections(:war_and_peace_pending)
        @book = @correction.correctable
        @admin = users(:admin_user)
      end

      test "writes an accepted column field" do
        result = Applier.call(correction: @correction, accepted: {"first_published_year" => "1867"}, admin: @admin)

        assert_predicate result, :success?
        assert_equal 1867, @book.reload.first_published_year
      end

      test "rejects the fields the admin did not accept" do
        Applier.call(correction: @correction, accepted: {"first_published_year" => "1867"}, admin: @admin)

        statuses = @correction.reload.correction_fields.order(:field_name).pluck(:field_name, :status)
        assert_equal [["first_published_year", "applied"], ["title", "rejected"]], statuses
        assert_equal "War and Peace", @book.reload.title
      end

      test "writes the admin's edited value, not the submitted one" do
        Applier.call(correction: @correction, accepted: {"first_published_year" => "1868"}, admin: @admin)

        assert_equal 1868, @book.reload.first_published_year
        assert_equal 1868, @correction.reload.correction_fields.find_by(field_name: "first_published_year").new_value
      end

      test "resolves the correction and stamps who did it" do
        freeze_time do
          Applier.call(correction: @correction, accepted: {"title" => "War & Peace"}, admin: @admin)

          @correction.reload
          assert_predicate @correction, :resolved?
          assert_equal [@admin, Time.current], [@correction.resolved_by, @correction.resolved_at]
        end
      end

      test "stamps applied_at on the applied field rows only" do
        Applier.call(correction: @correction, accepted: {"title" => "War & Peace"}, admin: @admin)

        applied = @correction.reload.correction_fields.find_by(field_name: "title")
        rejected = @correction.correction_fields.find_by(field_name: "first_published_year")
        assert_not_nil applied.applied_at
        assert_nil rejected.applied_at
      end

      test "writes a description field through its target" do
        correction = ::Correction.create!(correctable: @book, notes: nil,
          correction_fields_attributes: [{field_name: "description", old_value: "old", new_value: "A corrected summary."}])

        Applier.call(correction: correction, accepted: {"description" => "A corrected summary."}, admin: @admin)

        assert_equal "A corrected summary.", @book.reload.primary_description.content
      end

      test "a page_range correction re-derives book_length" do
        @book.update!(page_range: "1200", book_length: :very_long)
        correction = ::Correction.create!(correctable: @book, notes: nil,
          correction_fields_attributes: [{field_name: "page_range", old_value: "1200", new_value: "300"}])

        Applier.call(correction: correction, accepted: {"page_range" => "300"}, admin: @admin)

        assert_equal ["300", "medium"], [@book.reload.page_range, @book.book_length]
      end

      test "rolls everything back when the record is invalid" do
        correction = ::Correction.create!(correctable: @book, notes: nil,
          correction_fields_attributes: [{field_name: "title", old_value: "War and Peace", new_value: ""}])

        result = Applier.call(correction: correction, accepted: {"title" => ""}, admin: @admin)

        assert_not result.success?
        assert_includes result.errors.map { it[:detail] }.join, "Title can't be blank"
        assert_equal "War and Peace", @book.reload.title
        assert_predicate correction.reload, :pending?
        assert_predicate correction.correction_fields.first, :pending?
      end

      def lease!(correction, token: "tok", expires: 10.minutes.from_now)
        correction.update!(lease_token: token, lease_expires_at: expires)
      end

      test "resolves with nothing accepted, rejecting every proposed field" do
        result = Applier.call(correction: @correction, accepted: nil, admin: @admin)

        assert_predicate result, :success?
        assert_predicate @correction.reload, :resolved?
        assert @correction.correction_fields.all?(&:rejected?)
      end

      # A correction on a book that has no other rows, whose row is then removed without callbacks.
      def orphaned_correction
        book = ::Books::Book.create!(title: "Orphan")
        correction = ::Correction.create!(correctable: book, notes: nil, correction_fields_attributes: [
          {field_name: "first_published_year", old_value: 1869, new_value: 1867}
        ])
        ::Books::Book.where(id: book.id).delete_all
        correction
      end

      test "resolving with nothing accepted closes a correction whose record was deleted" do
        correction = orphaned_correction

        result = Applier.call(correction: correction.reload, accepted: {}, admin: @admin)

        assert_predicate result, :success?
        assert_predicate correction.reload, :resolved?
        assert correction.correction_fields.all?(&:rejected?)
      end

      test "accepting a field on a correction whose record was deleted is invalid" do
        correction = orphaned_correction

        result = Applier.call(correction: correction.reload, accepted: {"first_published_year" => "1867"}, admin: @admin)

        assert_equal :invalid, result.errors.first[:code]
        assert_predicate correction.reload, :pending?
      end

      test "an api resolve needs the live lease and a note" do
        lease!(@correction)
        call = ->(**o) { Applier.call(correction: @correction, accepted: {}, admin: @admin, via: "api", **o) }

        assert_equal :conflict, call.call(note: "ok", lease_token: "wrong").errors.first[:code]
        assert_equal :invalid, call.call(note: nil, lease_token: "tok").errors.first[:code]
        assert_predicate @correction.reload, :pending?

        lease!(@correction, expires: 1.minute.ago)
        assert_equal :conflict, call.call(note: "ok", lease_token: "tok").errors.first[:code]

        lease!(@correction)
        assert_predicate call.call(note: "ok", lease_token: "tok"), :success?
        @correction.reload
        assert_predicate @correction, :resolved?
        assert_equal ["ok", nil, nil], [@correction.resolution_notes, @correction.lease_token, @correction.lease_expires_at]
      end

      test "admin_ui resolves a row an agent holds" do
        lease!(@correction)

        result = Applier.call(correction: @correction, accepted: {}, admin: @admin)

        assert_predicate result, :success?
        assert_nil @correction.reload.lease_token
      end

      test "a needs_human correction can be resolved and keeps its reason when no note is given" do
        correction = corrections(:war_and_peace_needs_human)

        result = Applier.call(correction: correction, accepted: {}, admin: @admin)

        assert_predicate result, :success?
        assert_equal ["resolved", "No tool can change a cover."], [correction.reload.status, correction.resolution_notes]
      end

      test "an accepted key that is not a proposed field is invalid" do
        result = Applier.call(correction: @correction, accepted: {"subtitle" => "x"}, admin: @admin)

        assert_equal :invalid, result.errors.first[:code]
        assert_includes result.errors.first[:detail], "subtitle"
        assert_nil @book.reload.subtitle
        assert_predicate @correction.reload, :pending?
      end

      test "an accepted value of the wrong shape is invalid" do
        ["abc", [1867], {"a" => 1}].each do |bad|
          result = Applier.call(correction: @correction, accepted: {"first_published_year" => bad}, admin: @admin)

          assert_equal :invalid, result.errors.first[:code], bad.inspect
          assert_equal 1869, @book.reload.first_published_year
        end
        assert_predicate @correction.reload, :pending?
      end

      test "leading-zero, hex and out-of-range integers are invalid" do
        ["010", "0x7E3", "99999999999", 99_999_999_999, "1e3"].each do |bad|
          result = Applier.call(correction: @correction, accepted: {"first_published_year" => bad}, admin: @admin)

          assert_equal :invalid, result.errors.first[:code], bad.inspect
          assert_equal 1869, @book.reload.first_published_year
        end
      end

      test "a JSON integer is written" do
        result = Applier.call(correction: @correction, accepted: {"first_published_year" => 1867}, admin: @admin)

        assert_predicate result, :success?
        assert_equal 1867, @book.reload.first_published_year
      end

      test "a blank string clears an integer field" do
        result = Applier.call(correction: @correction, accepted: {"first_published_year" => ""}, admin: @admin)

        assert_predicate result, :success?
        assert_nil @book.reload.first_published_year
      end

      test "an agent cannot blank a year before 1900 by accepting a blank" do
        lease!(@correction)

        [nil, "", "  "].each do |blank|
          result = Applier.call(correction: @correction, accepted: {"first_published_year" => blank}, admin: @admin,
            note: "ok", via: "api", lease_token: "tok")

          assert_equal :invalid, result.errors.first[:code], blank.inspect
          assert_match(/best estimate/, result.errors.first[:detail])
          assert_equal 1869, @book.reload.first_published_year
        end
        assert_predicate @correction.reload, :pending?
      end

      test "an agent can blank a year from 1900 on" do
        @book.update!(first_published_year: 1950)
        lease!(@correction)

        result = Applier.call(correction: @correction, accepted: {"first_published_year" => nil}, admin: @admin,
          note: "ok", via: "api", lease_token: "tok")

        assert_predicate result, :success?
        assert_nil @book.reload.first_published_year
      end

      test "symbol keys validate and apply like string keys" do
        result = Applier.call(correction: @correction, accepted: {first_published_year: 1867}, admin: @admin)

        assert_predicate result, :success?
        assert_equal 1867, @book.reload.first_published_year
      end

      test "a non-hash accepted is invalid" do
        result = Applier.call(correction: @correction, accepted: ["title"], admin: @admin)

        assert_equal :invalid, result.errors.first[:code]
      end

      test "accepting nothing rejects every field and still resolves" do
        result = Applier.call(correction: @correction, accepted: {}, admin: @admin)

        assert_predicate result, :success?
        assert_predicate @correction.reload, :resolved?
        assert @correction.correction_fields.all?(&:rejected?)
      end

      # Codex P2: an admin can edit the proposed value to blank in the review form,
      # which Submission's own guard never sees. assign_description no-ops on blank,
      # so without this the field would be marked applied and the correction
      # resolved while the description on the page never changed.
      test "refuses a blank description at apply instead of reporting a false success" do
        correction = ::Correction.create!(correctable: @book, notes: nil,
          correction_fields_attributes: [{field_name: "description",
                                          old_value: "old text", new_value: "new text"}])

        result = Applier.call(correction: correction, accepted: {"description" => "  "}, admin: @admin)

        assert_not result.success?
        assert_includes result.errors.map { it[:detail] }.join, "cannot be cleared"
        assert_predicate correction.reload, :pending?
        assert_predicate correction.correction_fields.sole, :pending?
      end

      # Codex P2: the pending check used to run OUTSIDE the transaction, so two
      # concurrent applies both passed it and both wrote -- the second silently
      # overwriting the first admin's edited values and audit fields. lock! now
      # serialises them. Simulated by resolving the row underneath an in-flight
      # apply, which is the state the loser observes after waiting on the lock.
      test "refuses to apply a correction another admin resolved first" do
        correction = corrections(:war_and_peace_pending)
        ::Correction.where(id: correction.id).update_all(status: ::Correction.statuses[:resolved])

        result = Applier.call(correction: correction, accepted: {"title" => "War & Peace"}, admin: @admin)

        assert_not result.success?
        assert_includes result.errors.map { it[:detail] }.join, "already been resolved"
        assert_equal "War and Peace", @book.reload.title
      end

      test "refuses a correction that is not pending" do
        result = Applier.call(correction: corrections(:crime_resolved), accepted: {}, admin: @admin)

        assert_not result.success?
        assert_includes result.errors.map { it[:detail] }.join, "already been resolved"
      end

      # Reachable two ways: the legacy migrator writes with insert_all, which
      # bypasses the declared-field validation, and a field removed from a model's
      # declaration strands corrections already submitted against it. Neither may
      # 500 the admin.
      test "rejects a field whose name is no longer declared instead of raising" do
        correction = ::Correction.create!(correctable: @book, notes: "legacy")
        ::CorrectionField.insert_all([{
          correction_id: correction.id, field_name: "series_name",
          old_value: nil, new_value: "Discworld", status: 0,
          created_at: Time.current, updated_at: Time.current
        }])

        result = Applier.call(correction: correction, accepted: {"series_name" => "Discworld"}, admin: @admin)

        assert_predicate result, :success?
        assert_predicate correction.reload.correction_fields.sole, :rejected?
      end

      # Pins the branch order in apply_fields: undeclared must be checked before
      # @accepted, or a field that is BOTH undeclared and absent from accepted
      # falls into the ordinary update! branch, which re-runs
      # field_name_is_declared against the very field_name that fails it, and
      # raises instead of rejecting.
      test "rejects an undeclared field that is also absent from accepted, instead of raising" do
        correction = ::Correction.create!(correctable: @book, notes: "legacy")
        ::CorrectionField.insert_all([{
          correction_id: correction.id, field_name: "series_name",
          old_value: nil, new_value: "Discworld", status: 0,
          created_at: Time.current, updated_at: Time.current
        }])

        result = Applier.call(correction: correction, accepted: {}, admin: @admin)

        assert_predicate result, :success?
        assert_predicate correction.reload.correction_fields.sole, :rejected?
      end

      def alternate_title_correction(new_titles)
        ::Correction.create!(correctable: @book, notes: nil,
          correction_fields_attributes: [{field_name: "alternate_titles", old_value: [], new_value: new_titles}])
      end

      def seed_alternate_titles
        @book.update!(alternate_titles: [])
        ::Services::AlternateTitles::Writer.replace(record: @book, titles: %w[A B], source: :admin)
        @book.save!
      end

      test "accepted alternate titles remove the titles left out" do
        seed_alternate_titles
        correction = alternate_title_correction(%w[A C])

        result = Applier.call(correction: correction, accepted: {"alternate_titles" => %w[A C]}, admin: @admin)

        assert_predicate result, :success?
        rows = ::AlternateTitle.where(titleable: @book).index_by(&:title)
        assert_predicate rows["B"], :removed?
        assert_equal "removed by correction", rows["B"].reason
        assert_predicate rows["C"], :from_correction?
        assert_equal %w[A C], @book.reload.alternate_titles
      end

      test "accepted alternate titles reinstate a removed title" do
        seed_alternate_titles
        ::Services::AlternateTitles::Writer.replace(record: @book, titles: %w[A], source: :admin)
        @book.save!
        assert_predicate ::AlternateTitle.find_by!(titleable: @book, title: "B"), :removed?

        Applier.call(correction: alternate_title_correction(%w[A B]), accepted: {"alternate_titles" => %w[A B]}, admin: @admin)

        assert_predicate ::AlternateTitle.find_by!(titleable: @book, title: "B"), :kept?
        assert_equal %w[A B], @book.reload.alternate_titles
      end

      test "a rejected alternate titles correction changes no rows" do
        seed_alternate_titles
        before = ::AlternateTitle.where(titleable: @book).order(:id).pluck(:id, :title, :status)

        Applier.call(correction: alternate_title_correction(%w[A C]), accepted: {}, admin: @admin)

        assert_equal before, ::AlternateTitle.where(titleable: @book).order(:id).pluck(:id, :title, :status)
        assert_equal %w[A B], @book.reload.alternate_titles
      end
    end
  end
end
