# frozen_string_literal: true

module Services
  # The starting prompts the admin pages' Copy prompt buttons copy, rendered from
  # config/mcp/<domain>/prompts/<queue>.md.erb. Returns the String, or nil for a
  # domain with no prompt file for that queue (that page gets no button).
  #
  # Books is the only domain with prompts, so its item types are named here; a
  # second domain's template brings its own counts with it.
  class AgentPrompts
    QUEUES = %i[duplicates match_decisions repair_verdicts author_verdicts row_moves series book_submissions corrections].freeze

    DUPLICATE_TYPES = {pending_books: "Books::Book", pending_authors: "Books::Author"}.freeze
    DECISION_FINDERS = {
      pending_wikidata: "Services::Books::Authors::ResolveWikidata",
      pending_viaf: "Services::Books::Authors::ResolveViaf",
      pending_authors: "DataImporters::Books::Author::Finder"
    }.freeze
    BOOK_FINDER = "DataImporters::Books::Book::Finder"

    # single_batch is nil for the Copy prompt, which works a whole queue. The queue runner
    # passes {claims:, batch_limit:, key:} instead, and gets the prompt for one session: claim
    # one batch (up to `claims` of them), no loop, no watching, no sub-agents, and a JSON report.
    def self.call(domain:, queue:, single_batch: nil)
      new(domain: domain, queue: queue, single_batch: single_batch).call
    end

    # The copy prompt for one enrichment queue type, rendered from
    # config/mcp/<domain>/prompts/enrichment/<slug>.md.erb. The type's own
    # prompt_locals carry what the file shares with the paid task (its rules).
    # Nil when the type has no prompt file.
    def self.for_enrichment(type, single_batch: nil)
      file = Rails.root.join("config", "mcp", type.domain, "prompts", "enrichment", "#{type.slug}.md.erb")
      return unless file.exist?

      locals = {mcp_url: mcp_url, page_rule: page_rule, file_findings_rule: file_findings_rule(type.slug), type: type.slug, label: type.label,
                pending: ::EnrichmentRequest.for_kind(type.kind).pending.count}.merge(single_batch_locals(single_batch))
      ERB.new(file.read).result_with_hash(locals.merge(type.prompt_locals))
    end

    # The prompt that triages the findings backlog: two JSONL files in the agent's working
    # folder (rake books:corrections:findings_backlog and queue-runner findings-from-sessions)
    # whose lines are checked and, when still real, filed with file_correction.
    def self.for_findings_backlog
      file = Rails.root.join("config", "mcp", "books", "prompts", "findings_backlog.md.erb")
      ERB.new(file.read).result_with_hash(mcp_url: mcp_url, page_rule: page_rule, year_rule: year_rule)
    end

    # The list audit prompt. With a list, it audits that one list and shows its
    # current state (what get_admin_list returns); without, it works the queue.
    def self.for_list_audit(list: nil)
      file = Rails.root.join("config", "mcp", "books", "prompts", "list_audit.md.erb")
      locals = {mcp_url: mcp_url, remaining: list ? nil : ::Services::Lists::Audits::Queue.remaining, list: list,
                list_block: list && list_audit_block(list),
                page_rule: page_rule, covered_year_rule: covered_year_rule,
                file_findings_rule: file_findings_rule("list_audit"),
                year_rules: render_partial("list_year_ranking_rules", year: nil),
                research_rules: render_partial("list_research_rules", ranking_label: "the main ranking",
                  voter_rule_sentence: voter_rule_sentence(::Books::RankingConfiguration.default_primary, "the main ranking")),
                series_rule: render_partial("list_series_rule"),
                poets_rule: render_partial("list_poets_rule"),
                request_rules: render_partial("list_request_rules"),
                request_wait_rules: render_partial("list_request_wait_rules")}
      ERB.new(file.read, trim_mode: "-").result_with_hash(locals)
    end

    UNAPPROVED_STATUS_RULE = "Do not change `status` with `update_admin_list`: reject a list only with `reject_list`, " \
      "and a list goes live only through `finish_list_audit`."

    # The queue prompt for unapproved books lists, worked through claim_unapproved_lists.
    # With a list, it works that one list and shows its current state, as the one-list audit
    # prompt does; without, it works the queue.
    def self.for_unapproved_lists(list: nil, single_batch: nil)
      file = Rails.root.join("config", "mcp", "books", "prompts", "unapproved_lists.md.erb")
      locals = {mcp_url: mcp_url, counts: ::Services::Lists::Intake::Queue.counts, list: list,
                list_block: list && list_audit_block(list), ranking_table: ranking_table,
                page_rule: page_rule, covered_year_rule: covered_year_rule,
                file_findings_rule: file_findings_rule("unapproved_lists"),
                year_rules: render_partial("list_year_ranking_rules", year: nil),
                **single_batch_locals(single_batch),
                research_rules: render_partial("list_research_rules", ranking_label: "the main ranking",
                  voter_rule_sentence: voter_rule_sentence(::Books::RankingConfiguration.default_primary, "the main ranking"),
                  status_rule: UNAPPROVED_STATUS_RULE),
                series_rule: render_partial("list_series_rule"),
                poets_rule: render_partial("list_poets_rule"),
                request_rules: render_partial("list_request_rules"),
                request_wait_rules: render_partial("list_request_wait_rules")}
      ERB.new(file.read, trim_mode: "-").result_with_hash(locals)
    end

    # The ranking an agent's list can sit on without a covered_year: the global, unarchived
    # books rankings with no year. A year ranking is reached by setting covered_year, not
    # by id, so it is not listed.
    def self.ranking_table
      rankings = ::Books::RankingConfiguration.global.where(archived: false, year: nil).order(:id).to_a
      rows = rankings.map do |rc|
        name = rc.default_primary? ? "#{rc.name} (the main ranking)" : rc.name
        "| #{rc.id} | #{name} |"
      end
      (["| id | name |", "| --- | --- |"] + rows).join("\n") + "\n"
    end

    # The rule that tells an agent to decide covered_year, with the span of years that
    # have a year ranking today.
    def self.covered_year_rule
      years = ::Books::RankingConfiguration.year_rankings
      render_partial("list_covered_year_rule", min_year: years.minimum(:year), max_year: years.maximum(:year))
    end

    # The prompt for adding new lists to one ranking through create_admin_list. Nil unless
    # the ranking is a global, unarchived books ranking. It ends with an empty "Lists to add"
    # heading that the admin pastes the entries under.
    def self.for_new_lists(ranking_configuration:)
      ranking = ranking_configuration
      return unless ranking.is_a?(::Books::RankingConfiguration) && ranking.global? && !ranking.archived?

      file = Rails.root.join("config", "mcp", "books", "prompts", "new_lists.md.erb")
      locals = {mcp_url: mcp_url, ranking: ranking, year: ranking.year, page_rule: page_rule,
                file_findings_rule: file_findings_rule("new_lists"),
                covered_year_rule: covered_year_rule,
                year_rules: render_partial("list_year_ranking_rules", year: ranking.year),
                research_rules: render_partial("list_research_rules", ranking_label: "this ranking",
                  voter_rule_sentence: voter_rule_sentence(ranking, "this ranking")),
                series_rule: render_partial("list_series_rule"),
                poets_rule: render_partial("list_poets_rule"),
                request_rules: render_partial("list_request_rules"),
                request_wait_rules: render_partial("list_request_wait_rules")}
      ERB.new(file.read, trim_mode: "-").result_with_hash(locals)
    end

    # The web-reading rules every prompt that sends an agent to the web carries (the six
    # enrichment prompts and the five queue prompts that say "your own web search"): a page the
    # agent's own fetch cannot open is read through fetch_page before the agent skips or guesses,
    # Open Library is read with the lookup tools (open_library_rule, which this includes), and
    # our own sites are never read as a source (own_site_rule, which this includes too).
    def self.page_rule = render_partial("page_reading_rule", open_library_rule: open_library_rule, own_site_rule: own_site_rule).strip

    # How an agent reads Open Library: the admin lookup tools, not the page. page_rule carries
    # it; the corrections and book submissions prompts, which do not use page_rule, take it
    # by itself.
    def self.open_library_rule = render_partial("open_library_rule").strip

    # Our own sites are never a source: a page of ours shows the agent the record it is checking.
    # page_rule carries it, and the corrections and book submissions prompts take it by itself,
    # as they do open_library_rule.
    def self.own_site_rule = render_partial("own_site_rule").strip

    # The rule that sends a problem found on a book outside the agent's task to
    # file_correction, tagged with the queue it came from. Templates that do not use the
    # rule ignore it; where one does, queue_key is one of
    # Services::Corrections::AgentFiling::QUEUE_KEYS.
    def self.file_findings_rule(queue_key) = render_partial("file_findings_rule", queue_key: queue_key, year_rule: year_rule).strip

    # The rule that a book's first published year is estimated, never cleared for being
    # uncertain. It rides inside file_findings_rule, because most bad clears began as a
    # filed "clear this year"; the corrections and backlog prompts carry it themselves.
    def self.year_rule = render_partial("year_rule", modern_from: ::Services::Books::YearClear::MODERN_FROM).strip

    # The locals every queue template takes: the single_batch hash (nil for the Copy prompt)
    # and the rule that replaces the template's loop, watching and sub-agent lines.
    def self.single_batch_locals(single_batch)
      rule = single_batch ? render_partial("single_batch_rule", **single_batch.slice(:claims, :batch_limit, :key)).strip : nil
      {single_batch: single_batch, single_batch_rule: rule}
    end

    # A rule block the list prompts share, from config/mcp/books/prompts/_<name>.md.erb.
    def self.render_partial(name, **locals)
      file = Rails.root.join("config", "mcp", "books", "prompts", "_#{name}.md.erb")
      ERB.new(file.read, trim_mode: "-").result_with_hash(locals)
    end

    # The voter-count line of the research rules, stating the rule the ranking's weights use:
    # a fixed full-credit number when it sets one, else its median (50 when it has no counted
    # lists). With no ranking configuration the median is "not available".
    def self.voter_rule_sentence(ranking, ranking_label)
      rule = ranking&.voter_count_rule
      if rule&.fixed?
        "On #{ranking_label} a list needs #{rule.full_credit} voters to pay no voter penalty. Below that the penalty is " \
          "its maximum times (1 - ln(count) / ln(#{rule.full_credit})) to the power #{rule.exponent}, " \
          "and a count of 1 or fewer takes the full penalty."
      else
        median = ranking && (rule.full_credit || ::RankingConfiguration::DEFAULT_MEDIAN_VOTER_COUNT)
        "The median number of voters on #{ranking_label} is #{median.nil? ? "not available" : median}. " \
          "A voter count above the median costs nothing. At or below it the voter penalty is its maximum times " \
          "(1 - count / median) squared, and a count of 1 or fewer takes the full penalty."
      end
    end

    def self.list_audit_block(list)
      full = ::Api::V1::Admin::Books::ListFullResource.for(list)
      lines = ["id: #{list.id}", "name: #{list.name}", "source: #{value_text(list.source)}",
        "url: #{value_text(list.url)}", "year_published: #{value_text(list.year_published)}"]
      (::Api::V1::Admin::Books::ListFullResource::FIELDS - %w[name source url year_published]).each do |field|
        lines << "#{field}: #{value_text(full[field.to_sym]).gsub("\n", "\n  ")}"
      end
      lines << "penalties attached:"
      lines.concat(full[:penalties].map { |p| "  #{p[:id]} — #{p[:name]} (#{p[:kind]})" })
      lines << "  none" if full[:penalties].empty?
      lines.concat(weight_lines(full[:weight_details]))
      # The block sits inside a four-backtick fence in the prompt; no run of 4+ backticks
      # in a value may close it.
      lines.join("\n").gsub(/`{4,}/, "```")
    end

    def self.weight_lines(details)
      final = details.is_a?(Hash) && details["final_calculation"]
      return ["weight on the main ranking: not calculated yet"] if final.blank?

      lines = ["weight on the main ranking: #{final["final_weight"]} (total penalty #{final["total_penalty_percentage"]&.round(1)}%)"]
      Array(details["penalties"]).each do |p|
        lines << "  #{p["penalty_name"]} (#{p["source"]}): #{p["value"].to_f.round(1)}%"
      end
      lines
    end

    def self.value_text(value) = value.nil? ? "null" : value.to_s

    private_class_method :ranking_table, :covered_year_rule, :list_audit_block, :weight_lines, :value_text

    def self.mcp_url = "#{::Api::Host.base_url}/api/mcp/admin"

    def initialize(domain:, queue:, single_batch: nil)
      raise ArgumentError, "unknown queue #{queue.inspect}" unless QUEUES.include?(queue.to_sym)

      @domain = domain.to_s
      @queue = queue.to_sym
      @single_batch = single_batch
    end

    def call
      return unless file.exist?

      ERB.new(file.read).result_with_hash(
        {mcp_url: self.class.mcp_url, page_rule: self.class.page_rule, year_rule: self.class.year_rule,
         open_library_rule: self.class.open_library_rule,
         own_site_rule: self.class.own_site_rule,
         split_rule: self.class.render_partial("split_author_rule").strip,
         translator_rule: self.class.render_partial("translator_rule").strip,
         file_findings_rule: self.class.file_findings_rule(@queue.to_s)}
          .merge(self.class.single_batch_locals(@single_batch)).merge(counts)
      )
    end

    private

    def file
      Rails.root.join("config", "mcp", @domain, "prompts", "#{@queue}.md.erb")
    end

    def counts
      case @queue
      when :duplicates then duplicate_counts
      when :repair_verdicts then repair_verdict_counts
      when :author_verdicts then {pending_authors: ::Books::RepairVerdict.current.reimport_author.proposed.count}
      when :row_moves then {pending_row_moves: ::Books::RepairVerdict.current.reimport_row.proposed.count}
      when :series then series_counts
      when :book_submissions then book_submission_counts
      when :corrections then correction_counts
      else decision_counts
      end
    end

    # The proposed re-import matches by confidence, as the page's default view
    # shows them with kind=reimport_match.
    def repair_verdict_counts
      pending = ::Books::RepairVerdict.current.reimport_match.proposed.group(:confidence).count
      %w[high medium low].to_h { |level| [:"pending_#{level}", pending[level].to_i] }
    end

    # The queue page's tabs, so the prompt and the page say the same numbers.
    def book_submission_counts
      counts = ::Services::Books::BookSubmissions::QueueTabs.counts
      {pending_review: counts["needs_review"], pending_details: counts["needs_details"], needs_human: counts["needs_human"]}
    end

    # Reader corrections on this domain's records, as the corrections page's tabs count them.
    def correction_counts
      types = ::Services::Corrections::TypeRegistry.types_for_domain(@domain)
      scope = ::Correction.where(correctable_type: types)
      {pending_corrections: scope.where(status: :pending).count, needs_human_corrections: scope.where(status: :needs_human).count}
    end

    # The live (not deleted, not merged away) series, how many hold a single book,
    # and how many books sit in more than one of them.
    def series_counts
      live = ::Books::Series.active
      links = ::Books::SeriesBook.where(series_id: live.select(:id))
      {
        live_series: live.count,
        single_book_series: links.group(:series_id).having("COUNT(*) = 1").count.size,
        books_in_several_series: links.group(:book_id).having("COUNT(*) > 1").count.size
      }
    end

    # What a claim would hand out now, by record type, so the prompt counts the same
    # pairs the agent is given; the pairs waiting for a person are counted apart.
    def duplicate_counts
      waiting = ::Services::DuplicateCandidates::Queue.waiting(@domain).group(:item_type).count
      DUPLICATE_TYPES.transform_values { |type| waiting[type].to_i }.merge(
        needs_human: ::Services::DuplicateCandidates::Queue.needing_a_person(@domain).count
      )
    end

    # What a claim would hand out now, grouped by finder and outcome in one query, so
    # the prompt counts the same decisions the agent is given. A decision an agent
    # holds, one waiting for a person, a failed AI lookup, and a new-record decision
    # whose record does not exist yet are not in it.
    def decision_counts
      waiting = ::Services::MatchDecisions::Queue.waiting(@domain).group(:finder, :outcome).count
      per_finder = ->(finder) { waiting.sum { |(f, _), count| (f == finder) ? count : 0 } }
      book_created = waiting[[BOOK_FINDER, "unmatched"]].to_i

      DECISION_FINDERS.transform_values { |finder| per_finder.call(finder) }.merge(
        pending_book_matched: waiting[[BOOK_FINDER, "matched"]].to_i,
        pending_book_created: book_created,
        needs_human: ::Services::MatchDecisions::Queue.needing_a_person(@domain).count
      )
    end
  end
end
