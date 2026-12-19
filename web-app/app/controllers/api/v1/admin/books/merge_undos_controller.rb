# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # POST /api/v1/admin/books/merge_undos -- reverses a book or author merge by the
        # deleted record's id (Services::Books::UndoMerge). The survivor is the record the
        # merge's snapshot names, so destroy? is checked on it before anything is put back.
        # Root-anchor every ::Books:: reference in this namespace.
        class MergeUndosController < BaseController
          include ::Api::V1::Admin::StrictIds
          include MergeFlow

          NOTE_LIMIT = 1000
          TYPES = {
            "book" => {item_type: "Books::Book", model: "::Books::Book", policy: "::Books::BookPolicy", resource: :book_merge_resource},
            "author" => {item_type: "Books::Author", model: "::Books::Author", policy: "::Books::AuthorPolicy", resource: :author_merge_resource}
          }.freeze

          require_scope "books:admin:merge"

          def create
            kind = TYPES[params[:item_type].to_s]
            return render_problem(::Api::Problem.new(:invalid_parameter, detail: "item_type must be one of #{TYPES.keys.join(", ")}")) if kind.nil?

            source_id = parse_id(params[:id])
            return render_problem(::Api::Problem.new(:invalid_parameter, detail: "id must be a positive integer")) if source_id.nil?

            note = text_param!(:note, required: true, max_length: NOTE_LIMIT)
            dry_run = ActiveModel::Type::Boolean.new.cast(params[:dry_run]) || false
            same_work = ActiveModel::Type::Boolean.new.cast(params[:same_work]) || false

            snapshot = ::Books::MergeSnapshot.live.find_by(item_type: kind[:item_type], source_id: source_id)
            return render_problem(::Api::Problem.new(:not_found, detail: "No merge of #{params[:item_type]} #{source_id} is waiting to be undone")) if snapshot.nil?

            # A survivor that is gone has nothing to authorize against; the service answers that 422.
            survivor = kind[:model].constantize.find_by(id: snapshot.target_id)
            if survivor && !kind[:policy].constantize.new(current_principal.user, survivor).destroy?
              return render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not delete the surviving #{params[:item_type]}"))
            end

            result = ::Services::Books::UndoMerge.call(item_type: kind[:item_type], source_id: source_id, note: note, dry_run: dry_run, same_work: same_work)
            log_undo(kind[:item_type], source_id, snapshot.target_id, result, dry_run)
            return render_problem(::Api::Problem.new(refusal_code(result), detail: result.errors.join(", "))) unless result.success?

            render json: {
              data: {
                restored: result.data[:restored] && send(kind[:resource], result.data[:restored]),
                survivor: send(kind[:resource], result.data[:survivor]),
                report: result.data[:report]
              },
              meta: {dry_run: dry_run}
            }
          end

          private

          def refusal_code(result) = (result.data[:reason] == :not_found) ? :not_found : :unprocessable

          def outcome(result, dry_run)
            return "failed" unless result.success?

            dry_run ? "dry_run" : "succeeded"
          end

          def log_undo(item_type, source_id, target_id, result, dry_run)
            line = "event=api_admin_merge_undo outcome=#{outcome(result, dry_run)} token_id=#{current_principal.token.id} " \
              "token_kind=#{current_principal.token_kind} user_id=#{current_principal.user.id} record_type=#{item_type} " \
              "source_id=#{source_id} target_id=#{target_id}"
            line += " errors=#{result.errors.join("; ").inspect}" unless result.success?
            Rails.logger.info(line)
          end
        end
      end
    end
  end
end
