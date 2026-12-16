require "test_helper"

class AdminMailerTest < ActionMailer::TestCase
  setup do
    ENV["MAIL_FROM_ADDRESS"] = "contact@example.org"
    ENV["ADMIN_NOTIFICATION_EMAIL"] = "owner@example.org"
  end

  teardown do
    ENV.delete("MAIL_FROM_ADDRESS")
    ENV.delete("ADMIN_NOTIFICATION_EMAIL")
  end

  test "new_subscription goes to the admin address, not to the member" do
    membership = memberships(:regular_user_monthly)
    membership.update!(origin_domain: "music")

    mail = AdminMailer.new_subscription(membership)

    assert_equal ["owner@example.org"], mail.to
    assert_no_match(/#{Regexp.escape(membership.user.email)}/, mail.subject)
  end

  test "new_subscription names which site the sale came from" do
    membership = memberships(:regular_user_monthly)
    membership.update!(origin_domain: "games")

    mail = AdminMailer.new_subscription(membership)

    assert_match "The Greatest Games", mail.body.encoded
  end

  test "subscription_canceled goes to the admin address, not to the member" do
    membership = memberships(:regular_user_monthly)
    membership.update!(origin_domain: "music")

    mail = AdminMailer.subscription_canceled(membership)

    assert_equal ["owner@example.org"], mail.to
    assert_no_match(/#{Regexp.escape(membership.user.email)}/, mail.subject)
  end

  test "subscription_canceled names which site the membership was on" do
    membership = memberships(:regular_user_monthly)
    membership.update!(origin_domain: "games")

    mail = AdminMailer.subscription_canceled(membership)

    assert_match "The Greatest Games", mail.body.encoded
  end

  test "new_donation names the amount" do
    donation = donations(:regular_user_gift)
    donation.update!(amount_cents: 5000, domain: "books")

    mail = AdminMailer.new_donation(donation)

    assert_equal ["owner@example.org"], mail.to
    assert_match "$50.00", mail.body.encoded
  end

  test "anonymous_donation does not assume a user" do
    donation = donations(:regular_user_gift)
    donation.update!(user: nil, email: nil, amount_cents: 1000, domain: "books")

    mail = AdminMailer.anonymous_donation(donation)

    assert_equal ["owner@example.org"], mail.to
    assert_match "$10.00", mail.body.encoded
  end

  test "raises nothing useful-looking when ADMIN_NOTIFICATION_EMAIL is unset" do
    ENV.delete("ADMIN_NOTIFICATION_EMAIL")

    assert_raises(AdminMailer::MissingAdminAddress) do
      AdminMailer.new_subscription(memberships(:regular_user_monthly)).to
    end
  end

  test "new_correction goes to the admin address" do
    mail = AdminMailer.new_correction(corrections(:war_and_peace_pending))

    assert_equal ["owner@example.org"], mail.to
    # Case-insensitive: the subject follows this mailer's existing sentence-case
    # convention ("New membership on...", "New donation:...") -- "New correction
    # on...", lowercase c -- so a case-sensitive /Correction/ never matches it.
    assert_match(/Correction/i, mail.subject)
  end

  test "new_correction is branded for the record's domain" do
    mail = AdminMailer.new_correction(corrections(:war_and_peace_pending))

    assert_match(/The Greatest Books/, mail[:from].to_s)
  end

  # Books is MailBranding's DEFAULT_DOMAIN fallback, so the test above alone
  # cannot tell a correctly-resolved books domain from a resolution that fell
  # through to nil -- it would pass either way. A music correction has no such
  # cover: if TypeRegistry.domain_for silently returned nil here, MailBranding
  # would fall back to books branding and this assertion would catch it.
  test "new_correction is branded for a music record's domain, not books' fallback branding" do
    mail = AdminMailer.new_correction(corrections(:dark_side_pending))

    assert_match(/The Greatest Music/, mail[:from].to_s)
    assert_no_match(/The Greatest Books/, mail[:from].to_s)
    # admin_correction_url, not admin_books_correction_url -- music's admin
    # namespace has no domain infix (see Admin::CorrectionsController::ADMIN_PATHS).
    assert_match(%r{//dev\.thegreatestmusic\.org(:\d+)?/admin/corrections/\d+}, mail.body.encoded)
  end

  test "new_correction replies to a signed-in submitter" do
    mail = AdminMailer.new_correction(corrections(:war_and_peace_pending))

    assert_equal [users(:regular_user).email], mail.reply_to
  end

  test "new_correction sets no reply_to for an anonymous submitter" do
    mail = AdminMailer.new_correction(corrections(:war_and_peace_notes_only))

    assert_nil mail.reply_to
  end

  test "new_correction includes the notes and the proposed fields" do
    mail = AdminMailer.new_correction(corrections(:war_and_peace_pending))
    body = mail.text_part.body.to_s

    assert_match(/first published year/i, body)
    assert_match(/1867/, body)
    assert_match(/The first published year looks wrong/, body)
  end

  test "contact_message goes to the public contact address" do
    mail = AdminMailer.contact_message(contact_messages(:books_pending))

    assert_equal [SiteContact::ADDRESS], mail.to
  end

  test "contact_message names the site in the subject" do
    mail = AdminMailer.contact_message(contact_messages(:books_pending))

    assert_match(/The Greatest Books/, mail.subject)
  end

  test "contact_message replies to the sender" do
    message = contact_messages(:books_anonymous)
    mail = AdminMailer.contact_message(message)

    assert_equal [message.email], mail.reply_to
  end

  # A textarea submits CRLF. Unsaved on purpose (same pattern as
  # AdminMailerPreview's sample_membership/sample_donation) -- the subject is
  # built before delivery, so this never touches the database.
  test "contact_message collapses a multi-line body into a single clean subject line" do
    message = ContactMessage.new(
      domain: "books",
      email: "reader@example.org",
      message: "Hi,\r\n\r\nI wanted to say thanks for building this site.",
      created_at: Time.current
    )

    mail = AdminMailer.contact_message(message)

    assert_equal "Contact via The Greatest Books: Hi, I wanted to say thanks for building this site.",
      mail.subject
    assert_no_match(/[\r\n]/, mail.subject)
  end

  # Books is MailBranding's DEFAULT_DOMAIN fallback, so a books-only assertion
  # cannot tell a resolved domain from one that fell through to nil. A music
  # message has no such cover.
  test "contact_message is branded for a music message, not books' fallback" do
    mail = AdminMailer.contact_message(contact_messages(:music_pending))

    assert_match(/The Greatest Music/, mail[:from].to_s)
    assert_no_match(/The Greatest Books/, mail[:from].to_s)
  end

  test "contact_message includes the message body" do
    message = contact_messages(:books_anonymous)
    mail = AdminMailer.contact_message(message)

    assert_match(/RSS feed/, mail.text_part.body.to_s)
  end

  test "new_list_submission is addressed to the admin and names the list" do
    list = Books::List.create!(name: "Greatest Books Ever", status: :unapproved,
      submitted_at: Time.current, url: "https://example.com/greatest")

    mail = AdminMailer.new_list_submission(list)

    assert_equal [ENV["ADMIN_NOTIFICATION_EMAIL"]], mail.to
    assert_match "Greatest Books Ever", mail.subject
    assert_match "Greatest Books Ever", mail.body.encoded
  end

  test "new_list_submission replies to a signed-in submitter" do
    user = users(:regular_user)
    list = Books::List.create!(name: "With account", status: :unapproved,
      submitted_at: Time.current, submitted_by: user)

    mail = AdminMailer.new_list_submission(list)

    assert_equal [user.email], mail.reply_to
  end

  test "new_list_submission replies to an anonymous submitted email" do
    list = Books::List.create!(name: "Anon with email", status: :unapproved,
      submitted_at: Time.current, submitter_email: "reader@example.com")

    mail = AdminMailer.new_list_submission(list)

    assert_equal ["reader@example.com"], mail.reply_to
  end

  test "new_list_submission has no reply_to for a fully anonymous submission" do
    list = Books::List.create!(name: "Fully anon", status: :unapproved,
      submitted_at: Time.current)

    mail = AdminMailer.new_list_submission(list)

    assert_nil mail.reply_to
  end

  # submitter_email is anonymous, unvalidated input capped only at 255 chars --
  # a value that isn't a parseable address would otherwise be emitted raw into
  # Reply-To: and risk SendGrid rejecting the whole owner notification.
  test "new_list_submission has no reply_to for an unparseable submitter email" do
    list = Books::List.create!(name: "Not an email", status: :unapproved,
      submitted_at: Time.current, submitter_email: "not an email")

    mail = AdminMailer.new_list_submission(list)

    assert_nil mail.reply_to
  end

  # list.submitter_email is attacker-controlled, unvalidated public input --
  # List has no format validation on it (app/models/list.rb) and the submission
  # service caps only its length -- and new_list_submission puts it straight
  # into reply_to:. This pins that an embedded CR/LF can never terminate the
  # Reply-To header and start a new one (a Bcc:, a second Subject:, ...).
  #
  # Confirmed empirically before writing this: the Mail gem quoted-printable
  # -encodes a header value containing control characters instead of emitting
  # them raw, so a literal LF/CRLF here reaches the wire as the literal
  # characters "=0A"/"=0D=0A" -- never as an actual line break. Both hostile
  # shapes below produced that encoding; if the gem's behaviour ever changes
  # this test fails and reply_to needs an address-format guard before use.
  test "an embedded LF in submitter_email cannot inject a Bcc header" do
    list = Books::List.create!(name: "Hostile LF", status: :unapproved,
      submitted_at: Time.current, submitter_email: "a@b.com\nBcc: victim@example.com")

    mail = AdminMailer.new_list_submission(list)
    header_section = mail.encoded[0...mail.encoded.index("\r\n\r\n")]

    refute_match(/^Bcc:/i, header_section)
  end

  test "an embedded CRLF in submitter_email cannot inject a second Subject header" do
    list = Books::List.create!(name: "Hostile CRLF", status: :unapproved,
      submitted_at: Time.current, submitter_email: "a@b.com\r\nSubject: spam")

    mail = AdminMailer.new_list_submission(list)
    header_section = mail.encoded[0...mail.encoded.index("\r\n\r\n")]

    assert_equal 1, header_section.scan(/^Subject:/i).count
  end

  test "goodreads_import_finished goes to the configured address with a link to the admin page" do
    import = books_goodreads_imports(:regular_user_import)

    mail = AdminMailer.goodreads_import_finished(import)

    assert_equal [Rails.application.config.x.goodreads_imports.notify_to], mail.to
    assert_match(/Goodreads import/, mail.subject)
    assert_no_match(/#{Regexp.escape(import.user.email)}/, mail.subject)
    assert_match(%r{/admin/goodreads_imports/#{import.id}}, mail.body.encoded)
  end

  test "goodreads_import_finished says how many rows were not checked and, only for a stopped import, that lookups stopped" do
    import = books_goodreads_imports(:regular_user_import)
    2.times { |n| import.rows.create!(row_number: 9_000 + n, outcome: :unchecked, raw: {"Title" => "Unchecked #{n}"}) }

    mail = AdminMailer.goodreads_import_finished(import)
    [mail.text_part, mail.html_part].each do |part|
      assert_match(/Unchecked: 2/, part.body.decoded)
      assert_no_match(/Lookups stopped/, part.body.decoded)
    end

    import.update!(lookups: :stopped)
    mail = AdminMailer.goodreads_import_finished(import)
    [mail.text_part, mail.html_part].each do |part|
      assert_match(/Lookups stopped: too few of this file's books are on Goodreads/, part.body.decoded.gsub("&#39;", "'"))
    end
  end

  test "goodreads_import_finished says how many runs failed when the import failed after its retries" do
    import = books_goodreads_imports(:regular_user_import)
    import.update!(status: :failed, run_failures: 3, error: "RuntimeError: boom")

    mail = AdminMailer.goodreads_import_finished(import)

    [mail.text_part, mail.html_part].each do |part|
      assert_match(/Failed runs: 4/, part.body.decoded)
    end

    import.update!(status: :complete, run_failures: 0)
    assert_no_match(/Failed runs/, AdminMailer.goodreads_import_finished(import).text_part.body.decoded)
  end

  test "goodreads_import_finished shows one failed run for a file that could not be read" do
    import = books_goodreads_imports(:regular_user_import)
    import.update!(status: :failed, run_failures: 0, error: "ArgumentError: the uploaded file is not a readable Goodreads export")

    assert_match(/Failed runs: 1/, AdminMailer.goodreads_import_finished(import).text_part.body.decoded)
  end

  test "goodreads_import_finished shows no failed runs for a rejected import" do
    import = books_goodreads_imports(:regular_user_import)
    import.update!(status: :failed, run_failures: 2, review_status: :rejected, error: "rejected while running")

    assert_no_match(/Failed runs/, AdminMailer.goodreads_import_finished(import).text_part.body.decoded)
  end
end
