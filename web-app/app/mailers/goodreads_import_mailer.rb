# The one email a member can ask for about their Goodreads import, when it is
# done or has stopped for good. Sent by
# Services::Books::GoodreadsImports::EmailReader, which makes sure it is one.
#
# Always the books site: there is no Goodreads import anywhere else.
class GoodreadsImportMailer < ApplicationMailer
  def finished(import)
    @summary = Services::Books::GoodreadsImports::ImportSummary.new(import)
    notify(import, "Your Goodreads library is ready")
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
