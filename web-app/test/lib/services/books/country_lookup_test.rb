# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    class CountryLookupTest < ActiveSupport::TestCase
      def country(name) = ::Books::Country.find_by(name: name) || ::Books::Country.create!(name: name)

      test "from_text matches names case-insensitively and reports the rest" do
        french = books_countries(:french)

        result = CountryLookup.from_text(["french", "Martian", " French "])

        assert_equal [french], result.countries
        assert_equal ["Martian"], result.unmatched
      end

      test "from_text maps the duplicate spellings Books::Country already holds" do
        argentinian = country("Argentinian")
        new_zealand = country("New Zealand")
        korean = country("Korean")

        result = CountryLookup.from_text(["Argentine", "New Zealander", "South Korean"])

        assert_equal [argentinian, new_zealand, korean], result.countries
      end

      test "from_text never matches a placeholder row" do
        country("Multiple")

        result = CountryLookup.from_text(["Unknown", "Multiple"])

        assert_empty result.countries
        assert_equal ["Unknown", "Multiple"], result.unmatched
      end

      test "from_text never creates a country" do
        assert_no_difference -> { ::Books::Country.count } do
          CountryLookup.from_text(["Atlantean", "Krakatoan"])
        end
      end

      test "from_iso goes through the countries gem's nationality" do
        french = books_countries(:french)
        argentinian = country("Argentinian")
        bosnian = country("Bosnian")

        result = CountryLookup.from_iso(["fr", "AR", "BA", "ZZ"])

        assert_equal [french, argentinian, bosnian], result.countries
        assert_equal ["ZZ"], result.unmatched
      end

      test "from_wikidata uses the historical map first, without calling Wikidata for those items" do
        russian = country("Russian")
        client = mock("wikidata")
        client.expects(:country_codes).never

        result = CountryLookup.from_wikidata(["Q34266"], client: client)

        assert_equal [russian], result.countries
      end

      test "from_wikidata maps an item's ISO code, and reports an item it cannot place" do
        french = books_countries(:french)
        client = mock("wikidata")
        client.expects(:country_codes).with(["Q142", "Q33946"]).returns(
          "Q142" => {"code" => "FR", "label" => "France"},
          "Q33946" => {"code" => nil, "label" => "Czechoslovakia"}
        )

        result = CountryLookup.from_wikidata(["Q142", "Q33946"], client: client)

        assert_equal [french], result.countries
        assert_equal ["Q33946 Czechoslovakia"], result.unmatched
      end

      test "the historical map wins over an ISO code the countries gem does not know" do
        german = country("German")
        client = mock("wikidata")
        client.expects(:country_codes).never

        assert_equal [german], CountryLookup.from_wikidata(["Q16957"], client: client).countries
      end

      test "two items for one nationality give one country" do
        british = country("British")
        client = mock("wikidata")
        client.expects(:country_codes).with(["Q145"]).returns("Q145" => {"code" => "GB", "label" => "United Kingdom"})

        assert_equal [british], CountryLookup.from_wikidata(["Q145", "Q174193"], client: client).countries
      end

      test "from_text resolves a country name to its nationality row" do
        french = books_countries(:french)
        assert_equal [french], CountryLookup.from_text(["France"]).countries
      end

      test "England and English resolve to British, Scotland stays apart" do
        british = country("British")
        assert_equal [british], CountryLookup.from_text(["England"]).countries
        assert_equal [british], CountryLookup.from_text(["English"]).countries
        assert_equal [country("Scottish")], CountryLookup.from_text(["Scotland"]).countries
      end

      test "Northern Ireland and Northern Irish resolve to Irish" do
        irish = country("Irish")
        assert_equal [irish], CountryLookup.from_text(["Northern Irish"]).countries
        assert_equal [irish], CountryLookup.from_text(["Northern Ireland"]).countries
      end

      test "from_wikidata maps the home nation items onto British and Irish" do
        british = country("British")
        irish = country("Irish")
        client = mock("wikidata")
        client.expects(:country_codes).never

        assert_equal [british], CountryLookup.from_wikidata(["Q179876", "Q21"], client: client).countries
        assert_equal [irish], CountryLookup.from_wikidata(["Q26"], client: client).countries
      end

      test "merged-away names alias to their survivors" do
        {
          "Hong Kong" => "Hong Konger", "Vatican City" => "Vatican", "Myanmar" => "Burmese",
          "Botswana" => "Botswanan", "Tchadian" => "Chadian", "Somalian" => "Somali",
          "Uzbekistani" => "Uzbek", "Kyrgyzstani" => "Kyrgyz", "Laotian" => "Lao",
          "Nepali" => "Nepalese", "Kazakh" => "Kazakhstani", "Equatorial Guinean" => "Equatoguinean",
          "Genevan" => "Swiss", "Arabic" => "Arab"
        }.each do |text, survivor|
          assert_equal [country(survivor)], CountryLookup.from_text([text]).countries, text
        end
      end

      test "the accented and unhyphenated duplicates alias to their survivors" do
        burkinabe = country("Burkinabe")
        austro_hungarian = country("Austro-Hungarian")

        assert_equal [burkinabe], CountryLookup.from_text(["Burkinabé"]).countries
        assert_equal [austro_hungarian], CountryLookup.from_text(["Austro Hungarian"]).countries
      end

      test "every merged-away country has an alias for its retired name" do
        retired_names = {
          "burkinabe-f490d6f0-40e4-4b18-ae9d-ba4ca37dc323" => "burkinabé",
          "austro-hungarian-75a65147-d33d-4e0d-819b-d6d939e651cd" => "austro hungarian"
        }
        merges = Services::Books::Countries::CleanupMap.load.merges.except("mulitple", "mixed")

        merges.each_key do |slug|
          name = retired_names.fetch(slug) { slug.tr("-", " ") }
          assert CountryLookup::ALIASES.key?(name), "no alias for #{name}"
        end
      end

      test "deleted cleanup names have no alias, so once their rows are gone they stay unmatched" do
        names = ["Hebrew", "Yiddish", "Latin", "Jewish", "African", "Caribbean", "Krakatoa"]

        result = CountryLookup.from_text(names)

        assert_empty result.countries
        assert_equal names, result.unmatched
      end

      test "no lookup target is a country the cleanup map retires" do
        map = Services::Books::Countries::CleanupMap.load
        targets = CountryLookup::ALIASES.values + CountryLookup::COUNTRY_NAMES.values + CountryLookup::HISTORICAL.values

        targets.uniq.each do |name|
          assert_not map.retired?(name.parameterize), "#{name} is retired by the cleanup map"
        end
      end

      test "Niger never resolves to Nigerian" do
        country("Nigerian")
        assert_empty CountryLookup.from_text(["Niger"]).countries
        assert_equal ["Niger"], CountryLookup.from_text(["Niger"]).unmatched
        assert_empty CountryLookup.from_iso(["NE"]).countries
        nigerien = country("Nigerien")
        assert_equal [nigerien], CountryLookup.from_text(["Niger"]).countries
        assert_equal [nigerien], CountryLookup.from_iso(["NE"]).countries
      end

      test "a nationality row still wins over the country-name fallback" do
        french = books_countries(:french)
        assert_equal [french], CountryLookup.from_text(["French"]).countries
      end
    end
  end
end
