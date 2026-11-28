class Admin::Books::BuyLinksController < Admin::Books::BaseController
  def update
    buy_link = BuyLink.find(params[:id])
    book = buy_link.purchasable
    authorize book, :update?, policy_class: ::Books::BookPolicy

    attrs = buy_link_params.to_h
    if attrs.key?("pinned_code")
      attrs["pinned_code"] = attrs["pinned_code"].to_s.strip.presence
      if attrs["pinned_code"]
        attrs["status"] = :available
      elsif buy_link.bookshop_org?
        # No pin left: null checked_at so the scheduler re-checks it in ranked order.
        attrs["checked_at"] = nil
      end
    end

    if buy_link.update(attrs)
      redirect_to admin_books_book_path(book), notice: "Buy link updated."
    else
      redirect_to admin_books_book_path(book), alert: buy_link.errors.full_messages.to_sentence
    end
  end

  private

  def buy_link_params
    params.require(:buy_link).permit(:pinned_code, :hidden)
  end
end
