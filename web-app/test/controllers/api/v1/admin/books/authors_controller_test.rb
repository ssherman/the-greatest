require "test_helper"

module Api
  module V1
    module Admin
      module Books
        class AuthorsControllerTest < ActionDispatch::IntegrationTest
          setup do
            host! "dev-new.thegreatestbooks.org"
            @tolstoy = books_authors(:tolstoy)
            @king = books_authors(:king)
          end

          def json = response.parsed_body.deep_symbolize_keys

          def hits(*authors) = authors.map { |author| {id: author.id.to_s, score: 1.0, source: {}} }

          MERGE = ApiTokenSecrets::ADMIN

          def empty_author = ::Books::Author.create!(name: "Stranded Record #{SecureRandom.hex(3)}")

          test "delete removes an author with no books and no credits" do
            author = empty_author

            delete "/api/v1/admin/authors/#{author.id}", headers: bearer(MERGE)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [author.id, author.name, true], json[:data].values_at(:id, :name, :deleted)
            assert_nil json[:meta]
            assert_not ::Books::Author.exists?(author.id)
          end

          test "delete dry run changes nothing" do
            author = empty_author

            delete "/api/v1/admin/authors/#{author.id}", params: {dry_run: "true"}, headers: bearer(MERGE)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [author.id, true], [json[:data][:id], json[:meta][:dry_run]]
            assert ::Books::Author.exists?(author.id)
          end

          test "delete refuses an author who still has books, pointing at merge_author" do
            delete "/api/v1/admin/authors/#{@tolstoy.id}", headers: bearer(MERGE)
            assert_api_response_conform(status: 422, api: :admin)

            assert_match(/merge_author/, json[:detail])
            assert ::Books::Author.exists?(@tolstoy.id)
          end

          test "delete refuses an author with a credit on an edition or book" do
            author = empty_author
            ::Books::Credit.create!(author: author, creditable: books_books(:war_and_peace), role: :translator)

            delete "/api/v1/admin/authors/#{author.id}", headers: bearer(MERGE)
            assert_api_response_conform(status: 422, api: :admin)

            assert ::Books::Author.exists?(author.id)
          end

          test "delete of an unknown author is 404 and a bad dry_run is 400" do
            delete "/api/v1/admin/authors/999999999", headers: bearer(MERGE)
            assert_api_response_conform(status: 404, api: :admin)

            delete "/api/v1/admin/authors/#{empty_author.id}", params: {dry_run: "maybe"}, headers: bearer(MERGE)
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "delete needs the merge scope and an account allowed to delete the author" do
            author = empty_author
            delete "/api/v1/admin/authors/#{author.id}", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_response :forbidden
            assert_equal "insufficient_scope", json[:code]

            ::Books::AuthorPolicy.stubs(:new).returns(stub_everything(destroy?: false))
            delete "/api/v1/admin/authors/#{author.id}", headers: bearer(MERGE)
            assert_api_response_conform(status: 403, api: :admin)
            assert ::Books::Author.exists?(author.id)
          end

          test "results follow the search order and carry book_count" do
            ::Search::Books::Search::AuthorGeneral.expects(:call).with("t", size: 1000).returns(hits(@king, @tolstoy))

            get "/api/v1/admin/authors", params: {q: "t"}, headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [[@king.id, 2], [@tolstoy.id, 1]], json[:data].map { |a| [a[:id], a[:book_count]] }
            assert_equal ["person", false, 1828, 1910], json[:data].last.values_at(:kind, :provisional, :birth_year, :death_year)
          end

          test "renders the primary author rank, null when unranked" do
            RankedItem.create!(item: @tolstoy, ranking_configuration: ranking_configurations(:books_authors_global), rank: 4, score: 1)
            ::Search::Books::Search::AuthorGeneral.stubs(:call).returns(hits(@tolstoy, @king))

            get "/api/v1/admin/authors", params: {q: "t"}, headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [4, nil], json[:data].map { |a| a[:rank] }
          end

          test "pagination links carry q and can be followed" do
            ::Search::Books::Search::AuthorGeneral.stubs(:call).returns(hits(@king, @tolstoy))

            get "/api/v1/admin/authors", params: {q: "t", per_page: 1}, headers: bearer(ApiTokenSecrets::ADMIN_READ)
            next_link = json[:links][:next]

            assert_includes next_link, "q=t"
            get next_link, headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [@tolstoy.id], json[:data].map { |a| a[:id] }
          end

          test "includes provisional authors" do
            @king.update!(provisional: true)
            ::Search::Books::Search::AuthorGeneral.stubs(:call).returns(hits(@king))

            get "/api/v1/admin/authors", params: {q: "king"}, headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [true], json[:data].map { |a| a[:provisional] }
          end

          test "no hits is an empty page" do
            ::Search::Books::Search::AuthorGeneral.stubs(:call).returns([])

            get "/api/v1/admin/authors", params: {q: "zzz"}, headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [], json[:data]
          end

          test "a missing or blank q is a 400" do
            ::Search::Books::Search::AuthorGeneral.expects(:call).never

            get "/api/v1/admin/authors", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 400, api: :admin)
            get "/api/v1/admin/authors?q=%20", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "a public read token is refused with insufficient_scope" do
            get "/api/v1/admin/authors", params: {q: "t"}, headers: bearer(ApiTokenSecrets::MEMBER)
            assert_api_response_conform(status: 403, api: :admin)

            assert_equal "insufficient_scope", json[:code]
          end

          test "the route does not exist on the music host" do
            host! "dev.thegreatestmusic.org"

            get "/api/v1/admin/authors", params: {q: "t"}, headers: bearer(ApiTokenSecrets::ADMIN_READ)

            assert_response :not_found
          end

          test "show returns every editable field and the cleared field names" do
            author = books_authors(:tolstoy)
            ClearedField.create!(clearable: author, field_name: "death_year", cleared_via: :api)
            ClearedField.create!(clearable: author, field_name: "birth_year", cleared_via: :api)

            get "/api/v1/admin/authors/#{author.id}", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 200, api: :admin)

            data = response.parsed_body.deep_symbolize_keys[:data]
            assert_equal %i[id slug name sort_name kind birth_year death_year gender exclude_from_rankings alternate_names provisional cleared_fields], data.keys
            assert_equal [author.id, "Leo Tolstoy", "person", 1828, 1910, false, ["Lev Tolstoy", "Lev Nikolayevich Tolstoy"]],
              [data[:id], data[:name], data[:kind], data[:birth_year], data[:death_year], data[:exclude_from_rankings], data[:alternate_names]]
            assert_equal %w[birth_year death_year], data[:cleared_fields]
          end

          test "show of an unknown author is a 404" do
            get "/api/v1/admin/authors/999999999", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 404, api: :admin)
          end

          test "show refuses a non-admin token" do
            get "/api/v1/admin/authors/#{books_authors(:tolstoy).id}", headers: bearer(ApiTokenSecrets::MEMBER)
            assert_api_response_conform(status: 403, api: :admin)
          end

          # -- update ------------------------------------------------------

          def patch_author(body, author: @tolstoy, token: ApiTokenSecrets::ADMIN)
            patch "/api/v1/admin/authors/#{author.id}", params: body, as: :json, headers: bearer(token)
          end

          test "update changes only the fields sent and lists them in changed" do
            before = @tolstoy.slice(:name, :kind, :alternate_names)

            patch_author({sort_name: "Tolstoy, Leo"})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal "Tolstoy, Leo", @tolstoy.reload.sort_name
            assert_equal before, @tolstoy.slice(:name, :kind, :alternate_names)
            assert_equal ["sort_name"], json[:changed]
          end

          test "null on birth_year clears it and writes an api row" do
            @tolstoy.update!(birth_year: 1828)

            patch_author({birth_year: nil})
            assert_api_response_conform(status: 200, api: :admin)

            assert_nil @tolstoy.reload.birth_year
            row = ClearedField.find_by!(clearable: @tolstoy, field_name: "birth_year")
            assert_equal "api", row.cleared_via
            assert_includes json[:data][:cleared_fields], "birth_year"
          end

          test "alternate_names are replaced, stripped and blanks dropped" do
            patch_author({alternate_names: [" Lev Tolstoy ", "", "Tolstoi"]})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal ["Lev Tolstoy", "Tolstoi"], @tolstoy.reload.alternate_names
          end

          test "kind and exclude_from_rankings are written" do
            patch_author({kind: "pseudonym", exclude_from_rankings: true, death_year: 1910})
            assert_api_response_conform(status: 200, api: :admin)

            @tolstoy.reload
            assert_equal ["pseudonym", true, 1910], [@tolstoy.kind, @tolstoy.exclude_from_rankings, @tolstoy.death_year]
          end

          test "an unknown kind is a 422, an unknown key is a 422" do
            patch_author({kind: "bogus"})
            assert_api_response_conform(status: 422, api: :admin)

            patch_author({shoe_size: "male"})
            assert_api_response_conform(status: 422, api: :admin)
            assert_includes json[:detail], "shoe_size"
          end

          test "update sets and clears gender" do
            patch_author({gender: "male"})
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal ["male", ["gender"]], [json[:data][:gender], json[:changed]]

            patch_author({gender: nil})
            assert_api_response_conform(status: 200, api: :admin)
            assert_nil @tolstoy.reload.gender
          end

          test "an unknown gender is a 422 and a non-string is a 400" do
            patch_author({gender: "robot"})
            assert_response :unprocessable_entity
            patch_author({gender: 1})
            assert_response :bad_request
          end

          test "null kind is still refused" do
            patch_author({kind: nil})
            assert_response :bad_request
          end

          test "wrong types and an empty body are a 400" do
            [{}, {birth_year: "abc"}, {birth_year: 4000}, {exclude_from_rankings: "yes"}, {name: nil}, {alternate_names: "x"}].each do |body|
              patch_author(body)
              assert_response :bad_request, body.inspect
            end
          end

          test "a blank name is a 422 and writes nothing" do
            @tolstoy.update!(birth_year: 1828)

            assert_no_difference "ClearedField.count" do
              patch_author({name: "", birth_year: nil})
            end
            assert_api_response_conform(status: 422, api: :admin)
            assert_equal 1828, @tolstoy.reload.birth_year
          end

          test "update refuses a non-admin token and a read-only token, and 404s an unknown author" do
            patch_author({sort_name: "x"}, token: ApiTokenSecrets::MEMBER)
            assert_api_response_conform(status: 403, api: :admin)

            patch_author({sort_name: "x"}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)

            patch "/api/v1/admin/authors/999999999", params: {sort_name: "x"}, as: :json, headers: bearer(ApiTokenSecrets::ADMIN)
            assert_api_response_conform(status: 404, api: :admin)
          end

          # POST /api/v1/admin/authors

          def post_author(body, token: ApiTokenSecrets::ADMIN)
            post "/api/v1/admin/authors", params: body, as: :json, headers: bearer(token)
          end

          test "create makes the author and answers 201 in the shape of show" do
            ::Workflows::Books::AuthorEnrichment.stubs(:start)

            assert_difference "::Books::Author.count", 1 do
              post_author({name: "New Hand Made", alternate_names: [" Alt ", "", "Alt"], birth_year: 1900, death_year: nil})
            end
            assert_api_response_conform(status: 201, api: :admin)

            created = json[:data]
            author = ::Books::Author.find(created[:id])
            assert_equal ["New Hand Made", ["Alt"], 1900, nil], [author.name, author.alternate_names, author.birth_year, author.death_year]
            get "/api/v1/admin/authors/#{author.id}", headers: bearer(ApiTokenSecrets::ADMIN_READ)
            assert_equal json[:data].keys, created.keys
          end

          test "create with a qid stores it and starts the enrichment" do
            ::Workflows::Books::AuthorEnrichment.expects(:start).once

            post_author({name: "With Qid", wikidata_qid: "Q42"})

            assert_api_response_conform(status: 201, api: :admin)
            row = ::Books::Author.find(json[:data][:id]).identifiers.find_by!(identifier_type: :books_author_wikidata_qid)
            assert_equal ["Q42", "admin"], [row.value, row.source]
          end

          test "create accepts a lower-case qid and stores it upper-case" do
            ::Workflows::Books::AuthorEnrichment.expects(:start).once

            post_author({name: "Lower Qid", wikidata_qid: "q42"})

            assert_api_response_conform(status: 201, api: :admin)
            row = ::Books::Author.find(json[:data][:id]).identifiers.find_by!(identifier_type: :books_author_wikidata_qid)
            assert_equal "Q42", row.value
          end

          test "create answers 400 for a missing name, wrong types and a malformed qid" do
            [{}, {birth_year: 1900}, {name: 5}, {name: "X", alternate_names: "x"}, {name: "X", birth_year: "abc"},
              {name: "X", birth_year: 4000}, {name: "X", wikidata_qid: "7243"}, {name: "X", wikidata_qid: 42}, {name: "X", wikidata_qid: nil}].each do |body|
              assert_no_difference "::Books::Author.count" do
                post_author(body)
              end
              assert_api_response_conform(status: 400, api: :admin)
            end

            post "/api/v1/admin/authors", params: "{nope", headers: bearer(ApiTokenSecrets::ADMIN).merge("CONTENT_TYPE" => "application/json")
            assert_api_response_conform(status: 400, api: :admin)
          end

          test "create answers 422 for an unknown key and a blank name" do
            assert_no_difference "::Books::Author.count" do
              post_author({name: "X", gender: "male"})
              assert_api_response_conform(status: 422, api: :admin)
              assert_includes json[:detail], "gender"

              post_author({name: "   "})
              assert_api_response_conform(status: 422, api: :admin)
            end
          end

          test "create answers 409 naming the author who holds the qid" do
            @tolstoy.identifiers.create!(identifier_type: :books_author_wikidata_qid, value: "Q7243", source: :admin)

            assert_no_difference "::Books::Author.count" do
              post_author({name: "Another Tolstoy", wikidata_qid: "Q7243"})
            end
            assert_api_response_conform(status: 409, api: :admin)
            assert_includes json[:detail], @tolstoy.id.to_s
            assert_includes json[:detail], @tolstoy.name
          end

          test "create refuses a read-only token and a member token" do
            post_author({name: "X"}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)

            post_author({name: "X"}, token: ApiTokenSecrets::MEMBER)
            assert_api_response_conform(status: 403, api: :admin)
          end
        end
      end
    end
  end
end
