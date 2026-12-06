require "test_helper"

class Books::Covers::PromoteEditionCoversJobTest < ActiveSupport::TestCase
  def add_image(parent, width: 300, height: 450)
    image = parent.images.build(primary: true, metadata: {"source" => "amazon"})
    image.file.attach(io: StringIO.new(Vips::Image.black(width, height).write_to_buffer(".jpg")), filename: "c.jpg", content_type: "image/jpeg",
      metadata: {"width" => width, "height" => height, "identified" => true, "analyzed" => true})
    image.save!
    image
  end

  setup do
    @books = 2.times.map { |i| ::Books::Book.create!(title: "Promote #{i}") }
    @books.each do |book|
      edition = book.editions.create!(title: "Ed", book_binding: :paperback, language: languages(:english), metadata: {})
      add_image(edition)
    end
    # A book with no edition image is not a candidate.
    ::Books::Book.create!(title: "Promote none")
  end

  test "promotes the edition cover for each qualifying book and stops when the batch is not full" do
    Sidekiq::Testing.fake! do
      Books::Covers::PromoteEditionCoversJob.jobs.clear
      Books::Covers::PromoteEditionCoversJob.new.perform(@books.first.id - 1, 500)

      assert_empty Books::Covers::PromoteEditionCoversJob.jobs
    end
    @books.each { |book| assert_equal "edition", book.images.primary.first.metadata["source"] }
  end

  test "enqueues the next batch with the last id only when the batch was full" do
    Sidekiq::Testing.fake! do
      Books::Covers::PromoteEditionCoversJob.jobs.clear
      Books::Covers::PromoteEditionCoversJob.new.perform(@books.first.id - 1, 2)

      assert_equal [[@books.last.id, 2]], Books::Covers::PromoteEditionCoversJob.jobs.map { |j| j["args"] }
    end
  end

  test "skips books that already have a good cover" do
    add_image(@books.first)

    Sidekiq::Testing.fake! do
      Books::Covers::PromoteEditionCoversJob.new.perform(@books.first.id - 1, 500)
    end

    assert_equal "amazon", @books.first.images.primary.first.metadata["source"]
    assert_equal "edition", @books.last.images.primary.first.metadata["source"]
  end
end
