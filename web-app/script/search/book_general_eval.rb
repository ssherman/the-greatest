# frozen_string_literal: true

# Measures Search::Books::Search::BookGeneral against the live index. Read-only:
# it runs searches and reads the database, and writes nothing.
#
# Run it on main and on a branch that changes the query, against the same index,
# and compare the two tables. The samples are seeded, so both runs search for the
# same books (as long as the catalogue did not change in between):
#
#   bin/rails runner script/search/book_general_eval.rb
#   ssh <app host> 'docker exec -i <worker> bin/rails runner -' < script/search/book_general_eval.rb
#
# Four sets of target books, each searched the ways people search:
#   famous    ranked 1-1,000                     title, title + author, title + surname, alternate title
#   mid       ranked 3,000-20,000                same
#   unranked  random unranked, admin options      title, title + author
#   twins     unranked books whose title a ranked book also has: the title alone should
#             find the ranked namesake; title + author should find the unranked twin
#
# famous and mid use the public options (standalone books, no provisional ones).
# unranked and twins use the admin tools' options (every kind, provisional included),
# because those are the searches that look for unranked records on purpose.
#
# ENV: FAMOUS, MID, UNRANKED, TWINS (sample sizes), SEED.

SIZE = 50
srand((ENV["SEED"] || 42).to_i)
counts = {famous: 800, mid: 400, unranked: 600, twins: 400}.to_h { |k, v| [k, (ENV[k.to_s.upcase] || v).to_i] }

config = Books::RankingConfiguration.find_by(primary: true) or abort "no primary books ranking configuration"
ranked = RankedItem.where(ranking_configuration_id: config.id, item_type: "Books::Book")
rank_of = ranked.pluck(:item_id, :rank).to_h
unranked_pool = Books::Book.where(provisional: false).where.not(id: rank_of.keys)
namesake = Books::Book.where(id: rank_of.keys).pluck(:id, Arel.sql("lower(title)"))
  .group_by(&:last).transform_values { |rows| rows.map(&:first).min_by { |id| rank_of[id] } }

sets = {
  famous: [ranked.where(rank: 1..1000).order(:rank).limit(counts[:famous]).pluck(:item_id), false],
  mid: [ranked.where(rank: 3000..20_000).order(:item_id).pluck(:item_id).sample(counts[:mid]), false],
  unranked: [unranked_pool.order(:id).pluck(:id).sample(counts[:unranked]), true],
  twins: [unranked_pool.where("lower(title) IN (?)", namesake.keys).order(:id).pluck(:id).sample(counts[:twins]), true]
}
books = Books::Book.where(id: sets.values.flat_map(&:first)).includes(:authors).index_by(&:id)

def position(text, want, admin)
  options = admin ? {size: SIZE, book_kind: nil, include_provisional: true} : {size: SIZE}
  ids = Search::Books::Search::BookGeneral.call(text, options).map { |hit| hit[:id].to_i }
  (i = ids.index(want)) ? i + 1 : nil
end

stats = Hash.new { |h, k| h[k] = {n: 0, first: 0, top10: 0, rr: 0.0} }
sets.each do |set, (ids, admin)|
  ids.each do |id|
    book = books[id] or next
    author = book.authors.first
    queries = {title: book.title}
    if author
      queries[:title_author] = "#{book.title} #{author.name}"
      queries[:title_surname] = "#{book.title} #{author.name.split.last}" if %i[famous mid].include?(set)
    end
    alt = Array(book.alternate_titles).find { |t| t.present? && t.casecmp(book.title) != 0 }
    queries[:alt_title] = alt if alt && %i[famous mid].include?(set)

    queries.each do |type, text|
      want = (set == :twins && type == :title) ? namesake[book.title.downcase] : id
      pos = position(text, want, admin)
      s = stats[[set, type]]
      s[:n] += 1
      s[:first] += 1 if pos == 1
      s[:top10] += 1 if pos && pos <= 10
      s[:rr] += pos ? 1.0 / pos : 0
    end
  end
end

puts "books=#{books.size} #{sets.transform_values { |(ids, _)| ids.size }.inspect}"
puts "set       query              n    first    top10    MRR"
stats.each do |(set, type), s|
  puts format("%-9s %-14s %5d %7.1f%% %7.1f%% %6.3f", set, type, s[:n], 100.0 * s[:first] / s[:n], 100.0 * s[:top10] / s[:n], s[:rr] / s[:n])
end
