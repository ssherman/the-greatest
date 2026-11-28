class Admin::Books::BuyLinksController < Admin::Books::BaseController
  def update
    buy_link = BuyLink.find(params[:id])
    book = buy_link.purchasable
    authorize book, :update?, policy_class: ::Books::BookPolicy

    attrs = buy_link_params.to_h
    if attrs.key?("pinned_code")
      raw = attrs["pinned_code"].to_s.strip
      if raw.present?
        code = BuyLinks::Stores.for(buy_link.store).normalize_code(raw)
        return redirect_to admin_books_book_path(book), alert: "That is not a valid #{buy_link.display_name} code." if code.nil?

        attrs["pinned_code"] = code
        attrs["status"] = :available
        # The edition the pinned code belongs to, so the card never shows another edition next to it.
        attrs["variantable"] = edition_for_code(book, buy_link.store, code)
      else
        attrs["pinned_code"] = nil
        # No pin left: null checked_at so the scheduler re-checks it in ranked order.
        attrs["checked_at"] = nil if buy_link.bookshop_org?
      end
    end

    if buy_link.update(attrs)
      redirect_to admin_books_book_path(book), notice: "Buy link updated."
    else
      redirect_to admin_books_book_path(book), alert: buy_link.errors.full_messages.to_sentence
    end
  end

  private

  IDENTIFIER_TYPES = {"amazon" => "books_edition_asin", "bookshop_org" => "books_edition_isbn13"}.freeze

  def edition_for_code(book, store, code)
    book.editions.joins(:identifiers)
      .find_by(identifiers: {identifier_type: IDENTIFIER_TYPES.fetch(store), value: code})
  end

  def buy_link_params
    params.require(:buy_link).permit(:pinned_code, :hidden)
  end
end
