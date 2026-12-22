class AddressbooksController < ApplicationController
  before_action :set_addressbook, only: [:show, :edit, :update, :destroy, :export, :import, :regenerate_dav_password]

  def index
    @addressbooks = current_user.addressbooks
    # People only, as on the Contacts page — and one query for every card.
    book_ids = @addressbooks.map(&:id) + current_user.shared_addressbooks.pluck(:id)
    @contact_counts = Contact.individuals.non_bootstrap.where(addressbook_id: book_ids).group(:addressbook_id).count
  end

  def show
    # People only: group vCards and the encryption marker are not contacts to
    # list, and the Contacts page already counts the same way.
    scope = @addressbook.contacts.individuals.non_bootstrap.display_order
    @pagy, contacts = pagy(scope)
    @parsed_contacts = contacts.map do |c|
      display = c.encrypted? ? nil : Vcard::Parser.parse(c.vcard_data)
      { contact: c, display: display }
    end
    @groups = @addressbook.contact_groups.ordered.to_a
    @group_counts = ContactGroupMembership.joins(:contact)
      .where(contact_group_id: @groups.map(&:id), contacts: { kind: "individual" })
      .group(:contact_group_id).count
  end

  def new
    @addressbook = current_user.addressbooks.new
  end

  def create
    @addressbook = current_user.addressbooks.new(addressbook_params)
    if @addressbook.save
      # Shown once on the next page, like a regenerated one: without it the
      # first thing a new book needs is a "Regenerate" click.
      flash[:dav_password] = @addressbook.initial_dav_password
      redirect_to addressbook_path(@addressbook.uri), notice: "Address book created. Copy its DAV password now — it won't be shown again."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @addressbook.update(addressbook_params)
      redirect_to addressbook_path(@addressbook.uri), notice: "Address book updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @addressbook.destroy
    redirect_to all_contacts_path, notice: "Address book deleted."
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
      redirect_to addressbook_path(@addressbook.uri), alert: "Unknown export format."
    end
  end

  def regenerate_dav_password
    plaintext = @addressbook.regenerate_dav_password!
    flash[:dav_password] = plaintext
    redirect_to addressbook_path(@addressbook.uri), notice: "New DAV password generated. Copy it now — it won't be shown again."
  end

  def import
    file = params[:file]
    unless file.is_a?(ActionDispatch::Http::UploadedFile)
      return redirect_to addressbook_path(@addressbook.uri), alert: "Please select a file to import."
    end

    if file.size > Contacts::Importer::MAX_BYTES
      return redirect_to addressbook_path(@addressbook.uri),
                         alert: "File too large (max #{Contacts::Importer::MAX_BYTES / 1.megabyte} MB)."
    end

    result = Contacts::Importer.new(
      addressbook: @addressbook,
      file: file,
      filename: file.original_filename
    ).call

    notice = "Imported #{result.imported} new, updated #{result.updated} existing, #{result.unchanged} unchanged."
    if result.failed > 0
      notice += " #{result.failed} failed: #{result.errors.uniq.first(3).join('; ')}"
    end
    redirect_to addressbook_path(@addressbook.uri), notice: notice
  rescue Contacts::Importer::UnsupportedFormat
    redirect_to addressbook_path(@addressbook.uri), alert: "Unsupported file format. Please use .vcf, .csv, or .json."
  rescue Contacts::Importer::ParseError => e
    redirect_to addressbook_path(@addressbook.uri), alert: "Could not parse file: #{e.message}"
  end

  private

  def set_addressbook
    @addressbook = current_user.addressbooks.find_by!(uri: params[:uri])
  end

  def addressbook_params
    params.require(:addressbook).permit(:uri, :displayname, :description, :call_screening_policy, :family_sharing)
  end
end
