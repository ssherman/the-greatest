# frozen_string_literal: true

module Api
  module V1
    module Admin
      # Open Library records as the admin API answers with them. Key order here IS
      # the order in config/api/v1/admin_openapi.yaml. Each record carries its
      # openlibrary.org `url`, so an agent can cite it.
      #
      # Root-anchor ::Books:: here: a bare Books:: resolves inside Api::V1::Admin.
      module OpenLibraryResource
        def self.work(work)
          authors = work.author_keys.zip(work.author_names).map do |key, name|
            {key: key, name: name, url: url(:author, key)}
          end

          {type: "work", key: work.key, url: url(:work, work.key), title: work.title, subtitle: work.subtitle,
           description: work.description, authors: authors, subjects: work.subjects,
           year_evidence: work.year_evidence, popularity: work.popularity, redirected_from: work.redirected_from}
        end

        def self.edition(edition)
          linked = edition.work_key && {key: edition.work_key, url: url(:work, edition.work_key)}

          {type: "edition", key: edition.key, url: url(:edition, edition.key), work: linked,
           title: edition.title, subtitle: edition.subtitle, publish_year: edition.publish_year,
           publish_date_raw: edition.publish_date_raw, language_code: edition.language_code,
           page_count: edition.page_count, publisher: edition.publisher, physical_format: edition.physical_format,
           edition_name: edition.edition_name, series: edition.series, isbn13: edition.isbn13,
           isbn10: edition.isbn10, oclc: edition.oclc, lccn: edition.lccn, asin: edition.asin,
           goodreads: edition.goodreads, redirected_from: edition.redirected_from}
        end

        def self.author(author)
          {type: "author", key: author.key, url: url(:author, author.key), name: author.name,
           alternate_names: author.alternate_names, birth_year: author.birth_year,
           death_year: author.death_year, redirected_from: author.redirected_from}
        end

        # The date of the dump an answer was read from, e.g. "2026-11-30".
        def self.dump_date(source_version) = source_version&.dig(:dump_date)

        def self.url(kind, key) = ::Books::OpenLibrary::Ref.url(kind, key)
        private_class_method :url
      end
    end
  end
end
