require "test_helper"

module Books
  class FilterParamsTest < ActiveSupport::TestCase
    def resolve(hash)
      Books::FilterParams.call(ActionController::Parameters.new(hash))
    end

    def stub_country_merge(merges)
      Services::Books::Countries::CleanupMap.stubs(:load).returns(
        Services::Books::Countries::CleanupMap.new(merges: merges, deletions: {})
      )
    end

    test "no params resolves to empty filters" do
      result = resolve({})

      assert_empty result.categories
      assert_empty result.countries
      assert_nil result.year_start
      assert_nil result.year_end
    end

    test "resolves a single category slug" do
      result = resolve(category_id: "fiction")

      assert_equal [categories(:books_fiction_genre)], result.categories
    end

    test "resolves comma-joined category slugs sorted by slug" do
      result = resolve(category_id: "novels,fiction")

      assert_equal %w[fiction novels], result.categories.map(&:slug)
    end

    test "resolves comma-joined country slugs sorted by slug" do
      result = resolve(country_id: "japanese,french")

      assert_equal %w[french japanese], result.countries.map(&:slug)
    end

    test "raises on an unknown category slug" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(category_id: "no-such-genre")
      end
    end

    test "raises when only one of several category slugs is unknown" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(category_id: "fiction,no-such-genre")
      end
    end

    test "raises on a soft-deleted category slug" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(category_id: "retired-genre")
      end
    end

    test "raises on an unknown country slug" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(country_id: "atlantean")
      end
    end

    test "the year param sets both bounds" do
      result = resolve(year: "1984")

      assert_equal "1984", result.year_start
      assert_equal "1984", result.year_end
    end

    test "published_start and published_end map to the bounds" do
      result = resolve(published_start: "1900", published_end: "2000")

      assert_equal "1900", result.year_start
      assert_equal "2000", result.year_end
    end

    test "accepts a negative year for BC" do
      result = resolve(published_start: "-800")

      assert_equal "-800", result.year_start
    end

    test "raises on a non-integer year" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(published_start: "nineteen-eighty-four")
      end
    end

    test "raises on a year magnitude beyond a 4-byte integer" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(published_start: "99999999999999999999")
      end
    end

    test "raises at the exact 4-byte integer boundary" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(published_start: "2147483648")
      end
    end

    test "normalizes a zero-padded year" do
      result = resolve(published_start: "0001900")

      assert_equal "1900", result.year_start
    end

    test "normalizes negative zero to zero" do
      result = resolve(published_start: "-0")

      assert_equal "0", result.year_start
    end

    test "normalizes a zero-padded negative year" do
      result = resolve(published_start: "-000800")

      assert_equal "-800", result.year_start
    end

    test "ignores blank slug segments from a trailing comma" do
      result = resolve(category_id: "fiction,")

      assert_equal [categories(:books_fiction_genre)], result.categories
    end

    test "deduplicates a repeated category slug" do
      result = resolve(category_id: "fiction,fiction")

      assert_equal [categories(:books_fiction_genre)], result.categories
    end

    test "raises on a slug belonging to another domain's category" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(category_id: "rock")
      end
    end

    test "raises on a category slug with the wrong casing" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(category_id: "FICTION")
      end
    end

    test "raises when published_start arrives array-shaped" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(published_start: ["1900"])
      end
    end

    test "raises when published_start arrives hash-shaped" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(published_start: {"a" => "b"})
      end
    end

    test "raises when year arrives array-shaped" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(year: ["1984"])
      end
    end

    test "raises when year arrives hash-shaped" do
      assert_raises ActiveRecord::RecordNotFound do
        resolve(year: {"a" => "b"})
      end
    end

    test "caps categories at MAX_CATEGORIES" do
      assert_equal 6, Books::FilterParams::MAX_CATEGORIES

      slugs = (1..7).map { |n|
        Books::Category.create!(name: "Generated Genre #{n}", category_type: :genre).slug
      }

      result = Books::FilterParams.call(ActionController::Parameters.new(category_id: slugs.first(6).join(",")))
      assert_equal 6, result.categories.size

      assert_raises ActiveRecord::RecordNotFound do
        Books::FilterParams.call(ActionController::Parameters.new(category_id: slugs.join(",")))
      end
    end

    test "caps countries at MAX_COUNTRIES" do
      assert_equal 10, Books::FilterParams::MAX_COUNTRIES

      slugs = (1..11).map { |n|
        Books::Country.create!(name: "Generated Country #{n}").slug
      }

      result = Books::FilterParams.call(ActionController::Parameters.new(country_id: slugs.first(10).join(",")))
      assert_equal 10, result.countries.size

      assert_raises ActiveRecord::RecordNotFound do
        Books::FilterParams.call(ActionController::Parameters.new(country_id: slugs.join(",")))
      end
    end

    test "the cap counts unique slugs, not repeats" do
      repeated = (["fiction"] * 20).join(",")

      assert_nothing_raised do
        Books::FilterParams.call(ActionController::Parameters.new(category_id: repeated))
      end
    end

    test "a merged country slug resolves to the survivor and asks for a redirect" do
      stub_country_merge("francais" => "french")

      result = resolve(country_id: "francais")

      assert result.redirect?
      assert_equal [books_countries(:french)], result.countries
    end

    test "a merged country slug beside its survivor collapses to one" do
      stub_country_merge("francais" => "french")

      result = resolve(country_id: "francais,french")

      assert result.redirect?
      assert_equal [books_countries(:french)], result.countries
    end

    test "a live country slug needs no redirect" do
      stub_country_merge("francais" => "french")

      refute resolve(country_id: "french").redirect?
    end

    test "an unknown country slug still raises beside a merged one" do
      stub_country_merge("francais" => "french")

      assert_raises(Books::FilterParams::UnknownFilter) { resolve(country_id: "nope") }
    end

    test "an active slug needs no redirect" do
      refute resolve(category_id: "france").redirect?
    end

    test "a merged slug resolves to its target and asks for a redirect" do
      target = categories(:books_france_location)
      ::Books::Category.create!(name: "France (country)", slug: "france-country", category_type: :location, deleted: true, merged_into: target)

      result = resolve(category_id: "france-country")

      assert result.redirect?
      assert_equal [target], result.categories
    end

    test "an old slug from before a rename resolves through history" do
      category = ::Books::Category.create!(name: "Washington DC", category_type: :location)
      old_slug = category.slug
      category.update!(name: "Washington, D.C.")

      result = resolve(category_id: old_slug)

      assert result.redirect?
      assert_equal [category], result.categories
    end

    test "two slugs that resolve to the same category collapse to one" do
      target = categories(:books_france_location)
      ::Books::Category.create!(name: "France (country)", slug: "france-country", category_type: :location, deleted: true, merged_into: target)

      result = resolve(category_id: "france,france-country")

      assert result.redirect?
      assert_equal [target], result.categories
    end

    test "a slug deleted without a merge still raises" do
      assert_raises(ActiveRecord::RecordNotFound) { resolve(category_id: "retired-genre") }
    end

    test "a merged slug whose target was deleted as junk raises" do
      junk = ::Books::Category.create!(name: "Junk", category_type: :location, deleted: true)
      ::Books::Category.create!(name: "Junk Twin", slug: "junk-twin", category_type: :location, deleted: true, merged_into: junk)

      assert_raises(ActiveRecord::RecordNotFound) { resolve(category_id: "junk-twin") }
    end

    test "too many category slugs raises InvalidFilter naming category_id" do
      error = assert_raises(Books::FilterParams::InvalidFilter) { resolve(category_id: (1..7).map { "c#{it}" }.join(",")) }
      assert_equal "category_id", error.param
    end

    test "too many country slugs raises InvalidFilter naming country_id" do
      error = assert_raises(Books::FilterParams::InvalidFilter) { resolve(country_id: (1..11).map { "c#{it}" }.join(",")) }
      assert_equal "country_id", error.param
    end

    test "a malformed or out-of-range year raises InvalidFilter naming the param" do
      assert_equal "year", assert_raises(Books::FilterParams::InvalidFilter) { resolve(year: "18x5") }.param
      assert_equal "published_start", assert_raises(Books::FilterParams::InvalidFilter) { resolve(published_start: "-5000") }.param
      assert_equal "published_end", assert_raises(Books::FilterParams::InvalidFilter) { resolve(published_end: (Date.current.year + 6).to_s) }.param
    end

    test "an unknown category slug raises UnknownFilter with the slug" do
      error = assert_raises(Books::FilterParams::UnknownFilter) { resolve(category_id: "fiction,no-such-genre") }
      assert_equal ["category_id", "no-such-genre"], [error.param, error.slug]
    end

    test "an unknown country slug raises UnknownFilter with the slug" do
      error = assert_raises(Books::FilterParams::UnknownFilter) { resolve(country_id: "french,atlantis") }
      assert_equal ["country_id", "atlantis"], [error.param, error.slug]
    end

    test "both error classes are still RecordNotFound, so the web keeps its 404" do
      assert_operator Books::FilterParams::InvalidFilter, :<, ActiveRecord::RecordNotFound
      assert_operator Books::FilterParams::UnknownFilter, :<, ActiveRecord::RecordNotFound
    end
  end
end
