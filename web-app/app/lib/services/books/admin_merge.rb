# frozen_string_literal: true

module Services
  module Books
    # The Admin API's merge: validates, picks the merger for the record class
    # and turns the merger's `stats` into warnings an API client can read.
    #
    # The stats keys are interpreted in three places that must change together:
    # Actions::Admin::Books::MergeBook, Actions::Admin::Books::MergeAuthor (the
    # UI wording) and this service (the API wording). Root-anchor every Books::
    # constant: a bare one resolves to Services::Books.
    #
    # Never wrap this in a transaction: the mergers refuse to run inside one
    # (see the comment on ::Books::Book::Merger#call).
    class AdminMerge
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      MERGERS = {
        "Books::Book" => "Books::Book::Merger",
        "Books::Author" => "Books::Author::Merger"
      }.freeze

      def self.call(source:, target:, dry_run: false, precondition: nil)
        new(source:, target:, dry_run:, precondition:).call
      end

      # precondition: see Books::Book::Merger. Books only.
      def initialize(source:, target:, dry_run: false, precondition: nil)
        @precondition = precondition
        raise ArgumentError, "source and target must be the same class" unless source.instance_of?(target.class)
        raise ArgumentError, "#{source.class} cannot be merged" unless MERGERS.key?(source.class.name)

        @source = source
        @target = target
        @dry_run = dry_run
      end

      def call
        return failure(["Cannot merge a record with itself"]) if @source.id == @target.id
        return success([]) if @dry_run

        merger_class = MERGERS.fetch(@source.class.name).constantize
        merger = @precondition ? merger_class.new(source: @source, target: @target, precondition: @precondition) : merger_class.new(source: @source, target: @target)
        result = merger.call
        return failure(result.errors, result.data) unless result.success?

        success(warnings_for(merger.stats))
      end

      private

      def book? = @source.is_a?(::Books::Book)

      def warnings_for(stats)
        warnings = []

        if stats[:post_commit_error].present?
          what = book? ? "Search reindexing, ranking recalculation and the generated favorites rebuild" : "Search reindexing and ranking recalculation"
          warnings << {code: "post_commit_error",
                       detail: "#{what} could not be scheduled (#{stats[:post_commit_error]}); they will need to be re-run."}
        end

        if book?
          rejections = Array(stats[:identifier_rejections_dropped])
          if rejections.any?
            listed = rejections.map { |r| "#{r[:family]} #{r[:value]} (rejected on book #{r[:from_book_id]})" }.join("; ")
            warnings << {code: "identifier_rejections_dropped",
                         detail: "#{rejections.size} identifier rejection(s) were dropped because the merged book holds the rejected value: #{listed}. " \
                           "Review whether the value belongs on the surviving book.",
                         rejections: rejections}
          end

          authors = stats[:book_authors_not_transferred].to_i
          if authors.positive?
            names = Array(stats[:dropped_authors]).map { |a| "#{a[:name]} (author #{a[:id]})" }.join("; ")
            warnings << {code: "book_authors_not_transferred",
                         detail: "#{authors} author(s) on the duplicate are not on the surviving book and did not transfer: #{names}. " \
                           "Each is either a duplicate author record (merge it into the survivor's author with merge_author) " \
                           "or a co-author missing from the survivor (add it with add_book_author)."}
          end

          credits = stats[:credits_not_transferred].to_i
          if credits.positive?
            names = Array(stats[:dropped_credits]).map { |c| "#{c[:name]} as #{c[:role]} (author #{c[:id]})" }.join("; ")
            warnings << {code: "credits_not_transferred",
                         detail: "#{credits} credit(s) on the duplicate are not on the surviving book and did not transfer: #{names}. " \
                           "Each is either a duplicate author record (merge it with merge_author) or a credit missing from the survivor."}
          end
        end

        warnings
      end

      def success(warnings) = Result.new(success?: true, data: {warnings: warnings}, errors: [])

      def failure(errors, data = nil) = Result.new(success?: false, data: data, errors: errors)
    end
  end
end
