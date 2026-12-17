# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Evidence that books of one author may be the same work, shown to the AI beside the list. Each
      # kind is an array of id arrays, two ids or more. Evidence only: an ISBN is sometimes on the
      # wrong book.
      class Hints < Data.define(:title, :isbn, :goodreads_work)
        ISBN_TYPES = %i[books_work_isbn13 books_work_ean13 books_work_isbn10 books_work_asin].freeze

        def self.for(entries)
          ids = entries.map(&:id)
          new(title: titles(entries), isbn: isbns(ids), goodreads_work: GoodreadsWorks.by_work(ids).values)
        end

        # Books sharing a title, a title and subtitle, or an alternate title, when the numbers in
        # their own titles agree: "Saga: Vol. 2" and "Saga: Vol. 3" are two books. Pure.
        def self.titles(entries)
          by_form = Hash.new { |hash, key| hash[key] = Set.new }
          entries.each do |entry|
            digits = "#{entry.title} #{entry.subtitle}".scan(/\d+/)
            forms(entry).each { |form| by_form[[form, digits]] << entry.id }
          end
          by_form.values.select { |ids| ids.size > 1 }.map { |ids| ids.to_a.sort }.uniq
        end

        def self.forms(entry)
          [entry.title, ::DataImporters::Books::Book::TitleForms.full(entry.title, entry.subtitle), *entry.alternate_titles]
            .map { |text| ::DataImporters::Books::Book::ExactLookup.key(text) }.reject(&:empty?).uniq
        end
        private_class_method :forms

        def self.isbns(ids)
          return [] if ids.empty?

          ::Identifier.where(identifiable_type: "Books::Book", identifiable_id: ids, identifier_type: ISBN_TYPES)
            .pluck(:identifiable_id, :value)
            .group_by { |_, value| value.to_s.strip.downcase }.reject { |value, _| value.empty? }
            .map { |_, rows| rows.map(&:first).uniq.sort }.select { |group| group.size > 1 }.uniq
        end
        private_class_method :isbns

        # The kinds of evidence that hold both books: "title", "isbn", "goodreads_work".
        def between(id_a, id_b)
          members.filter_map do |kind|
            kind.to_s if public_send(kind).any? { |ids| ids.include?(id_a) && ids.include?(id_b) }
          end
        end
      end
    end
  end
end
