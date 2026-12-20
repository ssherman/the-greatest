require "test_helper"

module Api
  module V1
    module Admin
      module Books
        class AgentQueuesControllerTest < ActionDispatch::IntegrationTest
          FIELDS = %w[key label waiting lease_minutes batch_limit prompt].freeze

          setup { host! "dev-new.thegreatestbooks.org" }

          def json = response.parsed_body

          def list(params: {}, token: ApiTokenSecrets::ADMIN_READ)
            get "/api/v1/admin/agent_queues", params: params, headers: bearer(token)
          end

          test "lists the eleven queues in work order with all six fields and conforms" do
            list
            assert_response :success
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal ::Services::AgentQueues::Catalog::KEYS, json["data"].map { |row| row["key"] }
            assert_equal 11, json["data"].size
            json["data"].each { |row| assert_equal FIELDS.sort, row.keys.sort }
          end

          test "hands the parsed claims to the catalog as Integers under String keys" do
            ::Services::AgentQueues::Catalog.expects(:call).with(domain: "books", claims: {"origin" => 3}, default_claims: 2).returns([])
            list(params: {claims_per_session: 2, claims: {origin: 3}})
            assert_response :success
          end

          test "with no parameters the catalog gets no overrides and one claim" do
            ::Services::AgentQueues::Catalog.expects(:call).with(domain: "books", claims: {}, default_claims: 1).returns([])
            list
            assert_response :success
          end

          test "claims_per_session given as an array is a 400" do
            get "/api/v1/admin/agent_queues?claims_per_session[]=2", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_response :bad_request
          end

          test "a per-queue claim given as an array is a 400" do
            get "/api/v1/admin/agent_queues?claims[origin][]=1", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_response :bad_request
          end

          test "claims_per_session out of range is a 400" do
            list(params: {claims_per_session: 6})
            assert_response :bad_request
          end

          test "claims_per_session that is not an integer is a 400" do
            list(params: {claims_per_session: "two"})
            assert_response :bad_request
          end

          test "a per-queue claim of zero is a 400" do
            list(params: {claims: {origin: 0}})
            assert_response :bad_request
          end

          test "an unknown queue key is a 400" do
            list(params: {claims: {nope: 2}})
            assert_response :bad_request
          end

          test "claims that is not a map is a 400" do
            list(params: {claims: "origin"})
            assert_response :bad_request
          end

          test "no token is a 401" do
            get "/api/v1/admin/agent_queues"
            assert_response :unauthorized
          end

          test "a member token is a 403" do
            list(token: ApiTokenSecrets::MEMBER)
            assert_response :forbidden
          end
        end
      end
    end
  end
end
