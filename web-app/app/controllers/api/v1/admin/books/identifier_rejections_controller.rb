# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # GET    /api/v1/admin/books/:id/identifier_rejections                -- identifiers removed from a book for good
        # DELETE /api/v1/admin/books/:id/identifier_rejections/:rejection_id  -- undo one: put its rows back
        #
        # A rejection is made by IdentifiersController#book_destroy; the undo is
        # Services::Books::IdentifierRejections::Restore.
        # Root-anchor every ::Books:: reference in this namespace.
        class IdentifierRejectionsController < BaseController
          include ::Api::V1::Admin::StrictIds

          require_scopes index: "books:admin:read", destroy: "books:admin:write"

          def index
            book = find_book
            return if performed?

            rejections = ::Books::IdentifierRejection.where(book_id: book.id).includes(:rejected_by).order(id: :desc)
            render_page(rejections, path: "/api/v1/admin/books/#{book.id}/identifier_rejections") do |rows|
              rows.map { |rejection| IdentifierRejectionResource.new(rejection).to_h }
            end
          end

          def destroy
            book = find_book
            return if performed?

            rejection = ::Books::IdentifierRejection.find_by(id: parse_id(params[:rejection_id]), book_id: book.id)
            unless rejection
              return render_problem(::Api::Problem.new(:not_found,
                detail: "No identifier rejection #{params[:rejection_id]} on book #{book.id}."))
            end
            unless ::Books::BookPolicy.new(current_principal.user, book).update?
              return render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not change this book's identifiers."))
            end

            shown = IdentifierRejectionResource.new(rejection).to_h
            result = ::Services::Books::IdentifierRejections::Restore.call(rejection: rejection)
            log_restore(rejection, result.data)
            restored = IdentifierResource.preload(result.data[:restored]).map { |row| IdentifierResource.new(row).to_h }
            render json: {data: shown, restored: restored, skipped: result.data[:skipped]}
          end

          private

          def find_book
            ::Books::Book.find_by(id: parse_id(params[:id])) || render_problem(
              ::Api::Problem.new(:not_found, detail: "No book #{params[:id]}.")
            )
          end

          def log_restore(rejection, data)
            Rails.logger.info("event=api_admin_identifier action=restore token_id=#{current_principal.token.id} " \
              "token_kind=#{current_principal.token_kind} user_id=#{current_principal.user.id} " \
              "record_type=Books::Book record_id=#{rejection.book_id} rejection_id=#{rejection.id} " \
              "restored=#{data[:restored].size} skipped=#{data[:skipped].size}")
          end
        end
      end
    end
  end
end
