require "test_helper"

class GoodreadsImportMailerTest < ActionMailer::TestCase
  include GoodreadsImportHelper

  setup do
    @import = Books::GoodreadsImport.create!(user: users(:regular_user), status: :complete)
    {war_and_peace: {rating: 5, review_body: "Long."}, got: {rating: 4}}.each_with_index do |(book, row), index|
      edition = goodreads_edition(title: "Mail #{index}", book: books_books(book), resolution: :matched, resolved_at: Time.current)
      @import.rows.create!(row_number: index + 1, goodreads_edition: edition, outcome: :applied, **row)
    end
    @import.rows.create!(row_number: 3, outcome: :parked, raw: {"Title" => "Nowhere"})
  end

  def bodies(mail) = [mail.html_part, mail.text_part].map { |part| part.body.decoded.gsub(/<[^>]+>/, " ").squish }

  test "finished gives the numbers and a link to the summary on the books site" do
    mail = GoodreadsImportMailer.finished(@import)

    assert_equal [[users(:regular_user).email], "Your Goodreads library is ready"], [mail.to, mail.subject]
    assert_equal MailBranding.for(:books).from, mail[:from].value
    bodies(mail).each do |body|
      assert_includes body, "2 books from your file are in your library now, with 2 ratings and 1 review."
      assert_includes body, "We couldn't add 1 book."
    end
    [mail.html_part, mail.text_part].each { |part| assert_includes part.body.decoded, "//#{MailBranding.for(:books).url_options[:host]}" }
    assert_includes mail.text_part.body.decoded, "/my/goodreads-import/#{@import.id}"
  end

  test "stopped says so and links to the import" do
    mail = GoodreadsImportMailer.stopped(@import)

    assert_equal "Your Goodreads import stopped", mail.subject
    bodies(mail).each { |body| assert_includes body, "Anything already added is on your lists." }
    assert_includes mail.text_part.body.decoded, "/my/goodreads-import/#{@import.id}"
  end
end
