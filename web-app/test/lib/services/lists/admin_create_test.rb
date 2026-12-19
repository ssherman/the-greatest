require "test_helper"

module Services
  module Lists
    class AdminCreateTest < ActiveSupport::TestCase
      def create(attrs, ranking, user: users(:admin_user))
        AdminCreate.call(attrs: attrs, ranking_configuration_id: ranking.respond_to?(:id) ? ranking.id : ranking, user: user)
      end

      test "creates an unapproved, marked list on the ranking with an open audit for the user" do
        result = create({"name" => "Best of 2025", "url" => "https://example.com/best"},
          ranking_configurations(:books_global))
        assert result.success?
        list = result.data[:list]
        assert_instance_of ::Books::List, list
        assert list.unapproved?
        assert list.activate_after_audit
        assert list.items_need_revision
        assert ::RankedList.exists?(list_id: list.id, ranking_configuration_id: ranking_configurations(:books_global).id)
        audit = result.data[:audit]
        assert audit.in_progress?
        assert_equal [list.id, users(:admin_user).id], [audit.list_id, audit.user_id]
      end

      test "a verified finish without rows_match_source does not activate a created list" do
        result = create({"name" => "Partial"}, ranking_configurations(:books_global))
        list = result.data[:list]
        finished = Audits::Finish.call(audit: result.data[:audit], user: users(:admin_user), verdict: "verified",
          note: "Checked", sources: ["https://example.com/a"], rows_match_source: false)
        assert finished.success?
        refute finished.data[:activated]
        assert list.reload.unapproved?
        assert list.items_need_revision
      end

      test "a verified finish with rows_match_source activates a created list" do
        result = create({"name" => "Complete"}, ranking_configurations(:books_global))
        finished = Audits::Finish.call(audit: result.data[:audit], user: users(:admin_user), verdict: "verified",
          note: "Checked", sources: ["https://example.com/a"], rows_match_source: true)
        assert finished.data[:activated]
        assert result.data[:list].reload.active?
      end

      test "refuses a year ranking's id for a list with no covered_year, and accepts it with the matching year" do
        refused = create({"name" => "X"}, ranking_configurations(:books_year_2025))
        assert_not refused.success?
        assert_match(/set covered_year/, refused.errors.join)

        accepted = create({"name" => "X", "covered_year" => 2025}, ranking_configurations(:books_year_2025))
        assert accepted.success?
      end

      test "accepts the main ranking" do
        assert create({"name" => "X"}, ranking_configurations(:books_global)).success?
      end

      test "refuses a ranking that is not a global, unarchived books ranking and writes nothing" do
        [ranking_configurations(:books_user), ranking_configurations(:books_authors_global), ranking_configurations(:games_global)].each do |rc|
          assert_no_difference(["::List.count", "::RankedList.count", "::ListAudit.count"]) do
            result = create({"name" => "X"}, rc)
            refute result.success?
            assert_match(/ranking_configuration_id/, result.errors.join)
          end
        end
      end

      test "refuses an archived ranking" do
        rc = ranking_configurations(:books_inherited)
        rc.update!(archived: true)
        assert_no_difference(["::List.count", "::RankedList.count", "::ListAudit.count"]) do
          result = create({"name" => "X"}, rc)
          refute result.success?
          assert_match(/ranking_configuration_id/, result.errors.join)
        end
      end

      test "refuses an id with no ranking" do
        assert_no_difference(["::List.count", "::RankedList.count", "::ListAudit.count"]) do
          result = create({"name" => "X"}, 0)
          refute result.success?
          assert_match(/ranking_configuration_id 0/, result.errors.join)
        end
      end

      test "a failed validation writes nothing" do
        assert_no_difference(["::List.count", "::RankedList.count", "::ListAudit.count"]) do
          result = create({"name" => "X", "url" => "ftp://x"}, ranking_configurations(:books_global))
          refute result.success?
          assert_match(/Url/, result.errors.join)
        end
      end

      def stub_start_failure
        failure = Audits::Start::Result.new(success?: false, data: {conflict: true}, errors: ["start failed"])
        Audits::Start.stubs(:call).returns(failure)
      end

      test "a failed audit start rolls back the list and ranked list" do
        stub_start_failure
        assert_no_difference(["::List.count", "::RankedList.count", "::ListAudit.count"]) do
          result = create({"name" => "X"}, ranking_configurations(:books_global))
          refute result.success?
          assert_equal({}, result.data)
          assert_equal ["start failed"], result.errors
        end
      end

      test "a failed audit start rolls back even inside the caller's own transaction" do
        stub_start_failure
        lists_before = ::List.count
        ranked_before = ::RankedList.count
        result = nil
        ActiveRecord::Base.transaction do
          result = create({"name" => "X"}, ranking_configurations(:books_global))
        end
        refute result.success?
        assert_equal [lists_before, ranked_before], [::List.count, ::RankedList.count]
      end

      test "a nil estimated_quality stores 0" do
        result = create({"name" => "X", "estimated_quality" => nil}, ranking_configurations(:books_global))
        assert_equal 0, result.data[:list].estimated_quality
      end

      test "the new list is not in the audit queue" do
        list = create({"name" => "X"}, ranking_configurations(:books_global)).data[:list]
        ::ListAudit.where(list_id: list.id).update_all(lease_expires_at: 1.hour.ago)
        refute_includes ::Services::Lists::Audits::Queue.relation.pluck(:id), list.id
      end

      test "a list created with covered_year goes on that year's ranking" do
        result = create({"name" => "Best of 2025", "covered_year" => 2025}, nil)

        assert result.success?
        assert_equal [ranking_configurations(:books_year_2025).id],
          ::RankedList.where(list_id: result.data[:list].id).pluck(:ranking_configuration_id)
      end

      test "covered_year with a ranking_configuration_id naming another ranking is refused" do
        year = ranking_configurations(:books_year_2025)

        assert_no_difference "::Books::List.count" do
          result = create({"name" => "Best of 2025", "covered_year" => 2025}, ranking_configurations(:books_global))

          assert_not result.success?
          assert_includes result.errors.join, "id #{year.id}"
        end
      end

      test "covered_year with no year ranking creates nothing" do
        assert_no_difference "::Books::List.count" do
          assert_not create({"name" => "Best of 1971", "covered_year" => 1971}, nil).success?
        end
      end
    end
  end
end
