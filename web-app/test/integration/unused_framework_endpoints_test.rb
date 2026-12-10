require "test_helper"

# The app uploads through its own controllers and uses no cable, so the
# framework endpoints for those stay switched off.
class UnusedFrameworkEndpointsTest < ActionDispatch::IntegrationTest
  DATA = "data"

  setup { host! Rails.application.config.domains[:music] }

  test "direct uploads are not routed" do
    assert_direct_upload_not_routed
  end

  test "direct uploads are not routed on the books host" do
    host! Rails.application.config.domains[:books]
    assert_direct_upload_not_routed
  end

  test "direct uploads are not routed for a signed-in reader" do
    sign_in_as(users(:regular_user), stub_auth: true)
    assert_direct_upload_not_routed
  end

  test "disk uploads are not routed" do
    blob = ActiveStorage::Blob.create_before_direct_upload!(
      filename: "file.txt", byte_size: DATA.bytesize,
      checksum: Digest::MD5.base64digest(DATA), content_type: "text/plain"
    )
    ActiveStorage::Current.url_options = {host: Rails.application.config.domains[:music]}

    put URI(blob.service_url_for_direct_upload).path, params: DATA,
      headers: blob.service_headers_for_direct_upload

    assert_response :not_found
    refute blob.service.exist?(blob.key)
  end

  test "an admin image upload still stores and serves the file" do
    sign_in_as(users(:admin_user), stub_auth: true)

    assert_difference("Image.count", 1) do
      post admin_artist_images_path(music_artists(:david_bowie)), params: {
        image: {file: fixture_file_upload("test_image.png", "image/png"), notes: "upload", primary: false}
      }
    end
    file = Image.order(:id).last.file

    get rails_storage_proxy_path(file)
    assert_response :success
    assert_equal file_fixture("test_image.png").binread, response.body

    get rails_storage_redirect_path(file)
    follow_redirect!
    assert_response :success
    assert_equal file_fixture("test_image.png").binread, response.body
  end

  test "Action Cable is not mounted" do
    mounted = Rails.application.routes.routes.select(&:internal).map { |route| route.path.spec.to_s }.grep(/cable/)
    assert_empty mounted
  end

  private

  def assert_direct_upload_not_routed
    params = {blob: {filename: "file.txt", byte_size: DATA.bytesize,
                     checksum: Digest::MD5.base64digest(DATA), content_type: "text/plain"}}

    assert_no_difference("ActiveStorage::Blob.count") do
      post "/rails/active_storage/direct_uploads", params: params, as: :json
    end
    assert_response :not_found
  end
end
