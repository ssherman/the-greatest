class Admin::ImagesController < Admin::BaseController
  include Admin::DomainScopedAuth

  before_action :require_domain_write!, only: [:create, :update, :destroy, :set_primary]
  before_action :set_parent, only: [:index, :create]
  before_action :set_image, only: [:update, :destroy, :set_primary]

  def index
    @images = @parent.images.includes(file_attachment: :blob).order(primary: :desc, created_at: :desc)
    render layout: false
  end

  def create
    @image = @parent.images.build(image_params)

    if @image.save
      stamp_admin_source(@image)
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.replace(
              "flash",
              partial: "admin/shared/flash",
              locals: {flash: {notice: "Image uploaded successfully."}}
            ),
            turbo_stream.replace(
              "images_list",
              template: "admin/images/index",
              locals: {parent: @parent, images: @parent.images.includes(file_attachment: :blob).order(primary: :desc, created_at: :desc)}
            )
          ]
        end
        format.html do
          redirect_to redirect_path, notice: "Image uploaded successfully."
        end
      end
    else
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "flash",
            partial: "admin/shared/flash",
            locals: {flash: {error: @image.errors.full_messages.join(", ")}}
          ), status: :unprocessable_entity
        end
        format.html do
          redirect_to redirect_path, alert: @image.errors.full_messages.join(", ")
        end
      end
    end
  end

  def update
    if @image.update(image_params.except(:file))
      # Only making an image primary is a hand-picked cover. The edit form
      # resends primary for an already-primary image, so editing its notes must
      # not protect an automatic cover.
      stamp_admin_source(@image) if @image.saved_change_to_primary?
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.replace(
              "flash",
              partial: "admin/shared/flash",
              locals: {flash: {notice: "Image updated successfully."}}
            ),
            turbo_stream.replace(
              "images_list",
              template: "admin/images/index",
              locals: {parent: @image.parent, images: @image.parent.images.includes(file_attachment: :blob).order(primary: :desc, created_at: :desc)}
            )
          ]
        end
        format.html do
          redirect_to redirect_path, notice: "Image updated successfully."
        end
      end
    else
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "flash",
            partial: "admin/shared/flash",
            locals: {flash: {error: @image.errors.full_messages.join(", ")}}
          ), status: :unprocessable_entity
        end
        format.html do
          redirect_to redirect_path, alert: @image.errors.full_messages.join(", ")
        end
      end
    end
  end

  def destroy
    parent = @image.parent
    @image.destroy!

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace(
            "flash",
            partial: "admin/shared/flash",
            locals: {flash: {notice: "Image deleted successfully."}}
          ),
          turbo_stream.replace(
            "images_list",
            template: "admin/images/index",
            locals: {parent: parent, images: parent.images.includes(file_attachment: :blob).order(primary: :desc, created_at: :desc)}
          )
        ]
      end
      format.html do
        redirect_to redirect_path_for_parent(parent), notice: "Image deleted successfully."
      end
    end
  end

  def set_primary
    @image.update!(primary: true)
    stamp_admin_source(@image)

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace(
            "flash",
            partial: "admin/shared/flash",
            locals: {flash: {notice: "Primary image updated."}}
          ),
          turbo_stream.replace(
            "images_list",
            template: "admin/images/index",
            locals: {parent: @image.parent, images: @image.parent.images.includes(file_attachment: :blob).order(primary: :desc, created_at: :desc)}
          )
        ]
      end
      format.html do
        redirect_to redirect_path, notice: "Primary image updated."
      end
    end
  end

  private

  # A book or edition cover chosen by hand is never replaced by an automatic
  # source (Services::Books::Covers::Rules::PROTECTED_SOURCES). Other domains
  # carry no provenance.
  def stamp_admin_source(image)
    return unless image.primary?
    return unless image.parent.is_a?(::Books::Book) || image.parent.is_a?(::Books::Edition)

    image.update!(metadata: (image.metadata || {}).merge("source" => "admin"))
  end

  def domain_auth_parent
    if action_name.in?(%w[update destroy set_primary])
      Image.find(params[:id]).parent
    else
      Admin::DomainRouting.parent_from_params(params, domain: current_domain)
    end
  end

  def set_parent
    @parent = Admin::DomainRouting.parent_from_params(params, domain: current_domain)
  end

  def set_image
    @image = Image.find(params[:id])
  end

  def image_params
    params.require(:image).permit(:file, :notes, :primary)
  end

  def redirect_path
    redirect_path_for_parent(@image&.parent || @parent)
  end

  def redirect_path_for_parent(parent)
    Admin::DomainRouting.path_for(parent) || admin_root_path
  end
end
