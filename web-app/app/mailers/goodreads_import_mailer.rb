# The one email a member can ask for about their Goodreads import, when it is
# done or has stopped for good. Sent by
# Services::Books::GoodreadsImports::EmailReader, which makes sure it is one.
#
# Always the books site: there is no Goodreads import anywhere else.
class GoodreadsImportMailer < ApplicationMailer
  def finished(import)
    @summary = Services::Books::GoodreadsImports::ImportSummary.new(import)
    @with = {"rating" => @summary.ratings_count, "review" => @summary.reviews_count}.reject { |_, count| count.zero? }
      .map { |name, count| ActionController::Base.helpers.pluralize(ActiveSupport::NumberHelper.number_to_delimited(count), name) }.to_sentence
    notify(import, @summary.books_count.zero? ? "Your Goodreads import is done" : "Your Goodreads library is ready")
  end

  def stopped(import)
    notify(import, "Your Goodreads import stopped")
  end

  private

  def notify(import, subject)
    @url = books_my_goodreads_import_url(import, MailBranding.for(:books).url_options)
    branded_mail(domain: :books, to: import.user.email, subject: subject)
  end
end
