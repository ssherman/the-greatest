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
        EDITION_FIELDS = %i[title subtitle publish_year publish_date_raw language_code page_count publisher
          physical_format edition_name series isbn13 isbn10 oclc lccn asin goodreads].freeze
        private_constant :EDITION_FIELDS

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
           **edition_fields(edition), redirected_from: edition.redirected_from}
        end

        # A row of a work's editions: the work is named once in the page's meta,
        # and a listed edition carries no redirects.
        def self.listed_edition(edition)
          {key: edition.key, url: url(:edition, edition.key), **edition_fields(edition)}
        end

        def self.shelf_entry(entry)
          {key: entry.key, url: url(:work, entry.key), title: entry.title, readinglog_count: entry.readinglog_count,
           edition_count: entry.edition_count, ratings_count: entry.ratings_count, declared_year: entry.declared_year}
        end

        def self.author(author)
          {type: "author", key: author.key, url: url(:author, author.key), name: author.name,
           alternate_names: author.alternate_names, birth_year: author.birth_year,
           death_year: author.death_year, redirected_from: author.redirected_from}
        end

        # A work an identifier is on, with the editions of it that carry the identifier.
        def self.identifier_hit(hit)
          {work: {key: hit.work_key, url: url(:work, hit.work_key)}, redirected_from: hit.redirected_from,
           editions: hit.edition_keys.map { |key| {key: key, url: url(:edition, key)} },
           id_type: hit.id_type, value: hit.value}
        end

        # The date of the dump an answer was read from, e.g. "2026-11-30".
        def self.dump_date(source_version) = source_version&.dig(:dump_date)

        def self.url(kind, key) = ::Books::OpenLibrary::Ref.url(kind, key)

        def self.edition_fields(edition) = edition.to_h.slice(*EDITION_FIELDS)
        private_class_method :url, :edition_fields
      end
    end
  end
end
