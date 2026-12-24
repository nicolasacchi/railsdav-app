class AddressbooksController < ApplicationController
  # The parts of a book's page that ?section= opens. Without one it is the choice
  # for calls; the settings are the edit page.
  SECTIONS = %w[groups sharing files connection].freeze
  # What an import has to say is kept in the flash, which is a cookie: few
  # messages, and none that is long.
  IMPORT_MESSAGES_SHOWN = 5
  IMPORT_MESSAGE_BYTES = 230
  IMPORT_BYTES = 500
  IMPORT_ADDED_BYTES = 120
  SPREADSHEETS = %w[.xls .xlsx .xlsm .ods .numbers].freeze

  before_action :set_addressbook, only: [:show, :edit, :update, :destroy, :export, :import, :regenerate_dav_password, :create_call_lists]

  def index
    @addressbooks = current_user.addressbooks.default_first.includes(shares: :user).to_a
    @shares = current_user.accepted_addressbook_shares.includes(addressbook: :user).to_a
    @invitations = AddressbookShare.awaiting(current_user).includes(addressbook: :user).order(:id).to_a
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
    if name_free? && @addressbook.save
      # Shown once on the next page, like a regenerated one: without it the
      # first thing a new book needs is a "Regenerate" click.
      flash[:dav_password] = @addressbook.initial_dav_password
      redirect_to addressbook_path(@addressbook.uri), notice: t(".created")
    else
      # Made again from the name that is sent next.
      @addressbook.uri = nil if addressbook_params[:uri].blank?
      render :new, status: :unprocessable_content
    end
  end

  def edit
    load_book
  end

  def update
    @addressbook.assign_attributes(addressbook_params)
    if name_free? && @addressbook.save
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
    operation = Contacts::Operations::DeleteBook.run!(book: @addressbook, user: current_user, source: "web")
    notice = operation ? "#{helpers.operation_label(operation)}." : t(".deleted", name: @addressbook.displayname)
    redirect_to addressbooks_path, notice: notice, flash: { undo_operation_id: operation&.id }.compact
  end

  def export
    contacts = @addressbook.contacts.non_bootstrap.order(:uri)
    case params[:export_format]&.downcase
    when "vcf"
      send_data Contacts::Exporter.to_vcf(contacts), filename: Contacts::Exporter.filename(@addressbook.displayname, "vcf"), type: "text/vcard"
    when "csv"
      send_data Contacts::Exporter.to_csv(contacts.unencrypted), filename: Contacts::Exporter.filename(@addressbook.displayname, "csv"), type: "text/csv"
    when "json"
      send_data Contacts::Exporter.to_json(contacts.unencrypted), filename: Contacts::Exporter.filename(@addressbook.displayname, "json"), type: "application/json"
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

    errors, hints, kept = [result.errors.uniq, result.hints, result.kept].map { |messages| import_messages(messages) }
    added = result.added.map { |id, text| [id, text.truncate_bytes(IMPORT_ADDED_BYTES)] }
    flash[:import] = result.to_h.merge(errors: errors, hints: hints, kept: kept, more_kept: kept.size < result.kept.size, added: added)
    redirect_to section_path("files")
  rescue Contacts::Importer::UnsupportedFormat
    spreadsheet = SPREADSHEETS.include?(File.extname(file.original_filename).downcase)
    refuse_import(t(spreadsheet ? ".spreadsheet" : ".unsupported"))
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
    flash[:import_error] = message.truncate_bytes(800)
    redirect_to section_path("files")
  end

  def import_messages(messages)
    bytes = 0
    messages.first(IMPORT_MESSAGES_SHOWN).map { |message| message.truncate_bytes(IMPORT_MESSAGE_BYTES) }
            .take_while { |message| (bytes += message.bytesize) <= IMPORT_BYTES }
  end

  # Two books of one name could not be told apart, here or on a phone. Not a
  # validation: a phone names the books it makes as it likes.
  def name_free?
    return true unless @addressbook.new_record? || @addressbook.displayname_changed?

    name = @addressbook.displayname.to_s.squish
    twin = current_user.addressbooks.where.not(id: @addressbook.id).pluck(:displayname).find { |other| other.squish.casecmp?(name) }
    @addressbook.errors.add(:base, t("addressbooks.name_taken", name: twin)) if twin
    twin.nil?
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
