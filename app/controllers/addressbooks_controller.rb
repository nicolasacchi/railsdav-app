class AddressbooksController < ApplicationController
  # The parts of a book's page that ?section= opens. Without one it is the choice
  # for calls; the settings are the edit page.
  SECTIONS = %w[groups sharing files connection].freeze
  IMPORT_ERRORS_SHOWN = 5

  before_action :set_addressbook, only: [:show, :edit, :update, :destroy, :export, :import, :regenerate_dav_password, :create_call_lists]

  def index
    @addressbooks = current_user.addressbooks.default_first.includes(shares: :user).to_a
    @shares = current_user.accepted_addressbook_shares.includes(addressbook: :user).to_a
    # People only, as on the Contacts page — and one query for every row.
    book_ids = @addressbooks.map(&:id) + @shares.map(&:addressbook_id)
    @people_counts = Contact.individuals.non_bootstrap.where(addressbook_id: book_ids).group(:addressbook_id).count
  end

  def show
    @section = params[:section].presence_in(SECTIONS)
    load_book
    load_groups if @section == "groups"
    return unless flash[:dav_password]

    @dav_password = flash[:dav_password]
    no_store
  end

  def new
    # The column's default is a name; here the user gives one.
    @addressbook = current_user.addressbooks.new(displayname: "")
  end

  def create
    @addressbook = current_user.addressbooks.new(addressbook_params)
    @addressbook.uri = free_uri(@addressbook.displayname) if @addressbook.uri.blank?
    if @addressbook.save
      # Shown once on the next page, like a regenerated one: without it the
      # first thing a new book needs is a "Regenerate" click.
      flash[:dav_password] = @addressbook.initial_dav_password
      redirect_to addressbook_path(@addressbook.uri), notice: t(".created")
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
    load_book
  end

  def update
    if @addressbook.update(addressbook_params)
      choice = @addressbook.call_screening_policy
      notice = if addressbook_params.key?(:call_screening_policy)
        t(".calls_saved", choice: t("calling.policies.#{choice}"))
      else
        t(".updated")
      end
      redirect_to addressbook_path(@addressbook.uri), notice: notice
    else
      load_book
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    @addressbook.destroy
    redirect_to addressbooks_path, notice: t(".deleted", name: @addressbook.displayname)
  end

  def export
    contacts = @addressbook.contacts.non_bootstrap.order(:uri)
    case params[:export_format]&.downcase
    when "vcf"
      send_data Contacts::Exporter.to_vcf(contacts), filename: "#{@addressbook.uri}.vcf", type: "text/vcard"
    when "csv"
      send_data Contacts::Exporter.to_csv(contacts.unencrypted), filename: "#{@addressbook.uri}.csv", type: "text/csv"
    when "json"
      send_data Contacts::Exporter.to_json(contacts.unencrypted), filename: "#{@addressbook.uri}.json", type: "application/json"
    else
      redirect_to section_path("files"), alert: t(".unknown_format")
    end
  end

  def regenerate_dav_password
    flash[:dav_password] = @addressbook.regenerate_dav_password!
    redirect_to section_path("connection"), notice: t(".generated")
  end

  def create_call_lists
    if @addressbook.encryption_enabled?
      return redirect_to section_path("groups"), alert: t(".encrypted")
    end

    created = CallLists.create!(@addressbook)
    notice = created.any? ? t(".created", names: created.map(&:name).to_sentence) : t(".unchanged")
    redirect_to section_path("groups"), notice: notice
  end

  # What came of it is shown on the page itself: too much for a message that
  # goes away, and a refused file is chosen again right below.
  def import
    file = params[:file]
    return refuse_import(t(".no_file")) unless file.is_a?(ActionDispatch::Http::UploadedFile)
    if file.size > Contacts::Importer::MAX_BYTES
      return refuse_import(t(".too_large", size: Contacts::Importer::MAX_BYTES / 1.megabyte))
    end

    result = Contacts::Importer.new(
      addressbook: @addressbook,
      file: file,
      filename: file.original_filename
    ).call

    # The flash is a cookie: few errors, and none that is long.
    errors = result.errors.uniq.first(IMPORT_ERRORS_SHOWN).map { |error| error.truncate(160) }
    flash[:import] = result.to_h.except(:errors).merge(errors: errors)
    redirect_to section_path("files")
  rescue Contacts::Importer::UnsupportedFormat
    refuse_import(t(".unsupported"))
  rescue Contacts::Importer::ParseError => e
    refuse_import(t(".unreadable", error: e.message))
  end

  private

  def set_addressbook
    @addressbook = current_user.addressbooks.find_by!(uri: params[:uri])
  end

  # What the head and the list of parts say on every page of the book.
  def load_book
    @people_count = @addressbook.contacts.individuals.non_bootstrap.count
    @groups_count = @addressbook.contact_groups.count
    @public_link, @people_shares = @addressbook.shares.includes(:user).order(:created_at).partition(&:public_link?)
      .then { |links, people| [links.first, people] }
  end

  def load_groups
    @groups = @addressbook.contact_groups.ordered.to_a
    @group_counts = ContactGroupMembership.joins(:contact).merge(Contact.individuals)
      .where(contact_group_id: @groups.map(&:id))
      .group(:contact_group_id).count
  end

  def section_path(section)
    addressbook_path(@addressbook.uri, section: section)
  end

  def refuse_import(message)
    flash[:import_error] = message.truncate(400)
    redirect_to section_path("files")
  end

  # The address of a new book, from its name. It only has to be a valid one that
  # the user has not used yet.
  def free_uri(name)
    base = name.to_s.parameterize.truncate(40, omission: "").presence || t("addressbooks.new.uri_without_name")
    taken = current_user.addressbooks.where("uri LIKE ?", "#{base}%").pluck(:uri)
    ([base] + (2..).lazy.map { |number| "#{base}-#{number}" }.first(taken.size + 1)).find { |uri| taken.exclude?(uri) }
  end

  def addressbook_params
    params.require(:addressbook).permit(:uri, :displayname, :description, :call_screening_policy, :family_sharing)
  end
end
