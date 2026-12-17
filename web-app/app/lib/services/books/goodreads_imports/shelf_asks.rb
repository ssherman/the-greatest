# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Which rows of a book ask for which list, under which raw shelf names,
      # and in what order the asks put books on a list. WriteLibrary inserts
      # items by this and FinishLibrary puts them in the order it gives, so the
      # final order cannot drift from the insert order: both read it here.
      module ShelfAsks
        DEFAULT_SHELVES = LibraryRules::DEFAULT_SHELVES

        # What some rows ask of one list: its shelf key, the shelf names the
        # rows spell it with (Bookshelves keys positions by those), the rows.
        Ask = Struct.new(:key, :names, :rows, keyword_init: true)

        module_function

        # What the rows ask of each list, by shelf key: the three default
        # shelves as they are, any other shelf by name with hyphens as spaces.
        # `rows` answer to exclusive_shelf, shelves, row_number.
        def asks(rows)
          asks = {}
          rows.each do |row|
            names = []
            names << row.exclusive_shelf if row.exclusive_shelf.present?
            row.shelves.each { |shelf| names << shelf unless DEFAULT_SHELVES.key?(shelf) }
            names.uniq.each do |name|
              # A shelf with no name once hyphens become spaces ("-") has no
              # list to go on, and creating one raises.
              next if shelf_key(name).blank?

              ask = (asks[shelf_key(name)] ||= Ask.new(key: shelf_key(name), names: [], rows: []))
              ask.names << name unless ask.names.include?(name)
              ask.rows << row unless ask.rows.include?(row)
            end
          end
          asks.delete(:"currently-reading") if asks.key?(:read)
          asks.each_value { |ask| ask.rows.sort_by!(&:row_number) }
        end

        # A default shelf's key is a symbol of its raw name; any other shelf's
        # is a string, so a custom shelf that normalises to "read" (`read-`)
        # stays a custom list.
        def shelf_key(name)
          DEFAULT_SHELVES.key?(name) ? name.to_sym : name.tr("-", " ").squish.downcase
        end

        # Two shelves that lead to one list (the member renamed one): one item,
        # from both asks.
        def combine(first, second)
          Ask.new(key: first.key, names: (first.names + second.names).uniq,
            rows: (first.rows + second.rows).uniq.sort_by(&:row_number))
        end

        # Where an ask puts a book among the others on its list: by the lowest
        # position on that shelf over all the rows (blank last), then by the
        # lowest row number.
        def insert_key(ask)
          positions = ask.rows.flat_map { |row| ask.names.filter_map { |name| row.shelf_positions[name] } }
          [positions.min || Float::INFINITY, ask.rows.first.row_number]
        end
      end
    end
  end
end
