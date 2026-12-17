# Preview all emails at http://localhost:3000/rails/mailers/goodreads_import_mailer
class GoodreadsImportMailerPreview < ActionMailer::Preview
  def finished = GoodreadsImportMailer.finished(sample)

  def stopped = GoodreadsImportMailer.stopped(sample)

  private

  def sample = Books::GoodreadsImport.member.complete.last || raise("No finished Goodreads import to preview")
end
