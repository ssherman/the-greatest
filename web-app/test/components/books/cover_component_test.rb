# frozen_string_literal: true

require "test_helper"

class Books::CoverComponentTest < ViewComponent::TestCase
  setup do
    @book = Books::Book.find(books_books(:war_and_peace).id)
  end

  def add_cover(width:)
    image = @book.images.build(primary: true, metadata: {"source" => "amazon"})
    blob_metadata = {"identified" => true, "analyzed" => true}
    blob_metadata["width"] = width if width
    image.file.attach(io: StringIO.new(Vips::Image.black(10, 10).write_to_buffer(".jpg")),
      filename: "c.jpg", content_type: "image/jpeg", metadata: blob_metadata)
    image.save!
    @book = Books::Book.find(@book.id)
  end

  def component
    Books::CoverComponent.new(book: @book)
  end

  test "display_mode is placeholder with no primary image" do
    assert_equal :placeholder, component.display_mode
    assert_nil component.width
  end

  test "display_mode is full for a wide cover" do
    add_cover(width: 300)
    assert_equal :full, component.display_mode
  end

  test "display_mode is full when no width was recorded" do
    add_cover(width: nil)
    assert_equal :full, component.display_mode
    assert_nil component.width
  end

  test "display_mode is framed for 120 wide covers" do
    add_cover(width: 120)
    assert_equal :framed, component.display_mode
    assert_equal 120, component.width
  end

  test "display_mode is framed for 199 wide covers" do
    add_cover(width: 199)
    assert_equal :framed, component.display_mode
  end

  test "display_mode is full at exactly 200" do
    add_cover(width: 200)
    assert_equal :full, component.display_mode
  end

  test "renders the cover image for a full cover" do
    add_cover(width: 300)
    render_inline(component)
    assert_selector "img[alt='Cover of #{@book.title}']"
  end

  test "renders the cover image for a framed cover" do
    add_cover(width: 120)
    render_inline(component)
    assert_selector "img[alt='Cover of #{@book.title}']"
  end

  test "renders no cover image for a placeholder" do
    render_inline(component)
    assert_no_selector "img"
    assert_selector "[aria-hidden='true']"
  end
end
