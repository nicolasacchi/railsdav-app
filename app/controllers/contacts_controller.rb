class ContactsController < ApplicationController
  before_action :set_addressbook, except: [:index]
  before_action :set_contact, only: [:show, :edit, :update, :destroy, :export]
  before_action :require_writable_addressbook, only: [:new, :create, :edit, :update, :destroy]
  helper_method :contact_route_params, :writable_addressbook?, :nameless_card?, :editable_name

  FORM_FIELDS = {
    full_name: "Name", first_name: "First name", last_name: "Last name", name_prefix: "Prefix",
    middle_name: "Middle name", name_suffix: "Suffix", nickname: "Nickname", pronouns: "Pronouns",
    emails: "Email", phones: "Phone", organization: "Organization", title: "Title", role: "Role", note: "Notes",
    birthday: "Birthday", anniversary: "Anniversary", urls: "Website", addresses: "Addresses",
    impp: "Instant messaging", social_profiles: "Social profiles", gender: "Gender"
  }.freeze

  def index
    owned_addressbooks = current_user.addressbooks
    shared_shares = current_user.addressbook_shares.accepted.includes(addressbook: :user)
    shared_addressbooks = shared_shares.map(&:addressbook)

    @addressbooks_for_filter = owned_addressbooks.to_a + shared_addressbooks
    @writable_addressbooks = owned_addressbooks.to_a + shared_addressbooks.select { |ab|
      shared_shares.find { |s| s.addressbook_id == ab.id }&.writable?
    }

    @selected_addressbook_id = params[:addressbook_id]&.to_i
    addressbooks_to_show = if @selected_addressbook_id && @selected_addressbook_id > 0
      target = @addressbooks_for_filter.find { |ab| ab.id == @selected_addressbook_id }
      target ? [target] : @addressbooks_for_filter
    else
      @addressbooks_for_filter
    end

    addressbook_ids = addressbooks_to_show.map(&:id)
    scope = Contact.individuals.non_bootstrap.where(addressbook_id: addressbook_ids).display_order.order(id: :asc)

    # Group filtering
    @groups = ContactGroup.where(addressbook_id: addressbook_ids).ordered.to_a
    @group_counts = ContactGroupMembership.joins(:contact)
      .where(contact_group_id: @groups.map(&:id)).merge(Contact.individuals)
      .group(:contact_group_id).count
    @selected_group_id = params[:group_id]&.to_i
    if @selected_group_id && @selected_group_id > 0
      scope = scope.joins(:contact_group_memberships)
                   .where(contact_group_memberships: { contact_group_id: @selected_group_id })
    end

    @q = params[:q].to_s.strip
    scope = Contacts::Search.call(scope, @q, addressbooks: addressbooks_to_show)
    query_tokens = @q.split.map { |token| ContactSearchNormalization.normalize(token) }.reject(&:empty?)
    phone_queries = (query_tokens + [ContactSearchNormalization.normalize(@q)]).filter_map do |token|
      digits = ContactSearchNormalization.phone_digits(token)
      digits if token.match?(Contacts::Search::PHONE_PATTERN) && digits.length >= 3
    end.uniq

    @contact_count = scope.count
    @pagy, contacts = pagy(scope, count: @contact_count)

    ab_lookup = addressbooks_to_show.index_by(&:id)
    @parsed_contacts = contacts.map do |c|
      display = c.encrypted? ? nil : Vcard::Parser.parse(c.vcard_data)
      { contact: c, display: display, addressbook: ab_lookup[c.addressbook_id],
        search_context: matching_search_context(display, query_tokens, phone_queries) }
    end

    @grouped_contacts = @parsed_contacts.group_by do |item|
      first = item[:display]&.full_name&.strip&.first&.upcase || "#"
      first.match?(/[A-Z]/) ? first : "#"
    end
  end

  def show
    @display = @contact.encrypted? ? nil : Vcard::Parser.parse(@contact.vcard_data)
  end

  def new
    @contact = @addressbook.contacts.new
    @groups = @addressbook.contact_groups.ordered
  end

  def create
    raw = raw_vcard_param
    vcard_data = raw ? with_uid(raw) : Vcard::Parser.generate(contact_form_params)

    if raw.nil? && params[:group_ids].present?
      group_names = @addressbook.contact_groups.where(id: params[:group_ids]).pluck(:name)
      vcard_data = Vcard::Parser.update_categories(vcard_data, group_names) if group_names.any?
    end

    new_attrs = { uri: generate_uri, vcard_data: vcard_data }
    new_attrs[:call_screening_policy] = screening_policy_param if owner_of_addressbook?
    @contact = @addressbook.contacts.new(new_attrs)

    if (problem = unusable_card_reason(raw, require_identity: true))
      @contact.errors.add(:base, problem)
    elsif save_contact(@contact)
      @addressbook.record_sync_change!(uri: @contact.uri, change_type: "created")
      return redirect_to contact_page(@contact), notice: "Contact created."
    end

    @display = Vcard::Parser.parse(vcard_data)
    @groups = @addressbook.contact_groups.ordered
    render :new, status: :unprocessable_content
  end

  def edit
    if @contact.encrypted?
      return redirect_to contact_page(@contact),
                         alert: "Encrypted contacts can only be edited from the encrypting client."
    end
    @display = Vcard::Parser.parse(@contact.vcard_data)
    @groups = @addressbook.contact_groups.ordered
  end

  def update
    # A web save would replace the ciphertext with plaintext while the row
    # stays flagged encrypted — the original would be lost for every device.
    if @contact.encrypted?
      return redirect_to contact_page(@contact),
                         alert: "Encrypted contacts can only be edited from the encrypting client."
    end

    return render_edit_conflict if params[:card_etag].present? && params[:card_etag] != @contact.etag

    raw = raw_vcard_param
    form = contact_form_params.to_h
    # A request that carries no contact field at all (e.g. only the screening
    # policy) must leave the card as it is rather than blank its name.
    vcard_data = raw || (form.empty? ? @contact.vcard_data : Vcard::Parser.merge_form(@contact.vcard_data, form))

    ticked, unticked = raw.nil? ? group_changes : [[], []]
    if ticked.any? || unticked.any?
      kept = Vcard::Parser.categories(vcard_data).reject { |name| unticked.map(&:name).include?(ContactGroup.label(name)) }
      vcard_data = Vcard::Parser.update_categories(vcard_data, kept | ticked.map(&:name))
    end

    @contact.assign_attributes(vcard_data: vcard_data)
    @contact.call_screening_policy = screening_policy_param if owner_of_addressbook?

    if (problem = unusable_card_reason(raw, require_identity: false))
      @contact.errors.add(:base, problem)
    elsif save_contact(@contact) { announce_update(unticked) }
      return redirect_to contact_page(@contact), notice: "Contact updated."
    end

    # Fields filled from a rejected raw card would overwrite the contact as
    # soon as the user empties the raw box and saves again.
    @raw_vcard = raw
    @display = Vcard::Parser.parse(raw ? @contact.vcard_data_in_database : vcard_data)
    @groups = @addressbook.contact_groups.ordered
    render :edit, status: :unprocessable_content
  end

  def destroy
    uri = @contact.uri
    @contact.destroy!
    @addressbook.record_sync_change!(uri: uri, change_type: "deleted")
    redirect_to all_contacts_path, notice: "Contact deleted."
  end

  def export
    if @contact.encrypted?
      send_data @contact.vcard_data, filename: @contact.uri,
                type: "application/octet-stream", disposition: "attachment"
      return
    end

    case params[:export_format]&.downcase
    when "vcf"
      send_data @contact.vcard_data, filename: @contact.uri, type: "text/vcard"
    when "csv"
      send_data Contacts::Exporter.to_csv([ @contact ]), filename: "#{@contact.uri.sub('.vcf', '')}.csv", type: "text/csv"
    when "json"
      send_data Contacts::Exporter.to_json([ @contact ]), filename: "#{@contact.uri.sub('.vcf', '')}.json", type: "application/json"
    else
      redirect_to contact_page(@contact), alert: "Unknown export format."
    end
  end

  private

  # The page was opened on an older version of the card. The form comes back
  # with the current one, next to whatever the user had entered.
  def render_edit_conflict
    @display = Vcard::Parser.parse(@contact.vcard_data)
    @groups = @addressbook.contact_groups.ordered
    opened = opened_card
    @unsaved_fields = unsaved_fields(opened)
    raw = raw_vcard_param
    @unsaved_raw = raw unless opened
    @contact.errors.add(:base, "This contact was changed elsewhere while you were editing it, so nothing was saved. " \
                               "The form now shows the current version: make your changes again and save.")
    render :edit, status: :unprocessable_content
  end

  # The raw vCard box carries the version the page was opened on, unless the
  # user edited it. Browsers send its line breaks as CRLF.
  def opened_card
    raw = params[:raw_vcard].to_s
    text = [raw, raw.gsub("\r\n", "\n")].find do |candidate|
      params[:card_etag] == "\"#{Digest::SHA256.hexdigest(candidate)}\""
    end
    text && Vcard::Parser.parse(text)
  end

  # [label, text] of each field the user had changed, where the current contact
  # says something else.
  def unsaved_fields(opened)
    submitted = contact_form_params.to_h.symbolize_keys
    fields = FORM_FIELDS.filter_map do |name, label|
      next unless submitted.key?(name)

      text = field_text(name, submitted[name])
      next if [@display, opened].compact.any? { |card| text == field_text(name, shown_value(card, name)) }

      [label, text]
    end

    if params.key?(:group_ids)
      chosen = @groups.select { |group| Array(params[:group_ids]).include?(group.id.to_s) }
      fields << ["Groups", chosen.map(&:name).join(", ")] if chosen.map(&:id).sort != @contact.contact_group_ids.sort
    end
    if owner_of_addressbook? && params.key?(:call_screening_policy) &&
       screening_policy_param != @contact.call_screening_policy
      fields << ["Call screening", (screening_policy_param || "inherit").humanize]
    end
    fields
  end

  def shown_value(card, name)
    name == :full_name ? editable_name(card) : card.public_send(name)
  end

  # One text for a field, the same for a submitted value and for a parsed card,
  # with what an HTML input cannot hold (line breaks, partial dates) left out.
  def field_text(name, value)
    case name
    when :note
      value.to_s.gsub(/\r\n?/, "\n").strip
    when :birthday, :anniversary
      value.to_s[/\A\d{4}-\d{2}-\d{2}\z/].to_s
    when :emails, :phones, :urls
      value.map { |entry| one_line(entry.is_a?(Hash) ? entry[:value] : entry) }.reject(&:empty?).join("\n")
    when :addresses
      value.map(&:symbolize_keys).filter_map do |address|
        parts = address.values_at(:street, :city, :state, :zip, :country).map { |part| one_line(part) }.reject(&:empty?)
        type = address[:type].presence&.upcase || "HOME"
        "#{%w[HOME WORK].include?(type) ? type.capitalize : "Other"}: #{parts.join(", ")}" if parts.any?
      end.join("\n")
    when :impp, :social_profiles
      value.map { |entry| entry.symbolize_keys.values_at(:type, :value).map { |part| one_line(part) }.reject(&:empty?).join(": ") }
           .reject(&:empty?).join("\n")
    else
      one_line(value)
    end
  end

  def one_line(value)
    value.to_s.delete("\r\n").strip
  end

  # A card with a display name but no structured one, as written for captured
  # callers and by some clients.
  def nameless_card?(display)
    [display.first_name, display.last_name, display.middle_name, display.name_prefix, display.name_suffix].none?(&:present?)
  end

  # Blank when the display name only stands in for a missing one, so that it
  # keeps following the organization, e-mail or phone it was taken from.
  def editable_name(display)
    stand_in = display.organization.presence || display.emails.first&.dig(:value) || display.phones.first&.dig(:value)
    display.full_name unless nameless_card?(display) && display.full_name == stand_in
  end

  def matching_search_context(display, query_tokens, phone_queries)
    return if display.nil? || query_tokens.empty?

    values = display.emails.map { |email| [email[:value], false] } +
      display.phones.map { |phone| [phone[:value], true] } + [[display.organization, false]]
    match = values.find do |value, phone|
      next false if value.blank?

      normalized = ContactSearchNormalization.normalize(value)
      query_tokens.any? { |token| normalized.include?(token) } ||
        (phone && phone_queries.any? { |digits| ContactSearchNormalization.phone_digits(value).include?(digits) })
    end
    match&.first
  end

  # Every user owns a "default" book, so the uri alone cannot name a book that
  # was shared with them. Links to a book the user does not own carry its id in
  # ?ab=; it is honoured only for books the user owns or has an accepted share of.
  def set_addressbook
    uri = params[:addressbook_uri]
    @addressbook = if params[:ab].present?
      id = params[:ab].to_i
      current_user.addressbooks.find_by(id: id, uri: uri) ||
        current_user.shared_addressbooks.find_by(id: id, uri: uri)
    else
      current_user.addressbooks.find_by(uri: uri) || current_user.shared_addressbooks.find_by(uri: uri)
    end
    raise ActiveRecord::RecordNotFound, "Addressbook not found" unless @addressbook
  end

  def contact_route_params(addressbook)
    addressbook.user_id == current_user&.id ? {} : { ab: addressbook.id }
  end

  def contact_page(contact)
    addressbook_contact_path(@addressbook.uri, contact.uri, **contact_route_params(@addressbook))
  end

  def writable_addressbook?(addressbook)
    return true if addressbook.user_id == current_user&.id

    current_user.accepted_addressbook_shares.find_by(addressbook_id: addressbook.id)&.writable? || false
  end

  # The edit form always posts the collapsed "raw vCard" textarea pre-filled
  # with the stored card. Unless the user actually changed it, it must not win
  # over the fields they edited.
  def raw_vcard_param
    raw = params[:raw_vcard].to_s
    return nil if raw.strip.empty?
    return nil if @contact&.persisted? && same_card_text?(raw, @contact.vcard_data)

    raw
  end

  def same_card_text?(left, right)
    left.to_s.gsub(/\r\n?/, "\n").strip == right.to_s.gsub(/\r\n?/, "\n").strip
  end

  # A pasted card without a UID is valid input from most exporters.
  def with_uid(raw)
    return raw if Vcard::Parser.uid(raw)

    without_uid = Vcard::Parser.physical_properties(raw).reject { |line| Vcard::Parser.property_name(line) == "UID" }.join
    without_uid.sub(/^(VERSION:[^\r\n]*\r?\n)/i) { "#{$1}UID:#{SecureRandom.uuid}\r\n" }
  end

  def unusable_card_reason(raw, require_identity:)
    if raw
      "Raw vCard must start with BEGIN:VCARD" unless raw.strip.match?(/\ABEGIN:VCARD/i)
    elsif require_identity &&
          contact_form_params.to_h.slice("full_name", "first_name", "last_name", "organization").values.all?(&:blank?) &&
          Array(params[:emails]).all?(&:blank?) && Array(params[:phones]).all?(&:blank?)
      "Enter at least a name, an organization, an email or a phone number"
    end
  end

  # The groups the user ticked and unticked, against the boxes the page showed:
  # a list changed by a phone meanwhile is not the user's doing.
  def group_changes
    return [[], []] unless params.key?(:group_ids)

    chosen = Array(params[:group_ids]).map(&:to_i)
    shown = params.key?(:shown_group_ids) ? params[:shown_group_ids].to_s.split(",").map(&:to_i) : @contact.contact_group_ids
    groups = @addressbook.contact_groups.where(id: chosen | shown).to_a
    [groups.select { |group| (chosen - shown).include?(group.id) }, groups.select { |group| (shown - chosen).include?(group.id) }]
  end

  # Clients are told only when the card is another one than before. A group's
  # own card can list the contact too; it would bring an unticked group back.
  def announce_update(unticked)
    @addressbook.record_sync_change!(uri: @contact.uri, change_type: "modified") if @contact.saved_change_to_etag?
    unticked.each { |group| ContactGroup.find_by(id: group.id)&.unlist!(@contact) }
  end

  # The block runs in the transaction of a successful save.
  # A raw card can carry a UID another contact in this book already uses.
  def save_contact(contact)
    contact.transaction do
      contact.save.tap { |saved| yield if saved && block_given? }
    end
  rescue ActiveRecord::RecordNotUnique
    contact.errors.add(:base, "Another contact in this address book already uses this UID")
    false
  end

  def set_contact
    @contact = @addressbook.contacts.find_by!(uri: params[:uri])
  end

  def contact_form_params
    params.permit(
      :full_name, :first_name, :last_name, :middle_name, :name_prefix, :name_suffix,
      :nickname, :pronouns, :gender, :role,
      :organization, :title, :note, :birthday, :anniversary, :photo_url,
      emails: [], phones: [], urls: [],
      addresses: [:type, :street, :city, :state, :zip, :country],
      impp: [:type, :value],
      social_profiles: [:type, :value]
    )
  end

  def generate_uri
    "#{SecureRandom.uuid}.vcf"
  end

  def owner_of_addressbook?
    @addressbook&.user_id == current_user&.id
  end

  # Only the owner or a guest with an accepted write share may mutate contacts.
  # Without this, a read-only guest could POST/PATCH/DELETE directly since the
  # write UI is merely hidden, not enforced.
  def require_writable_addressbook
    return if owner_of_addressbook?

    share = current_user.accepted_addressbook_shares.find_by(addressbook_id: @addressbook.id)
    return if share&.writable?

    redirect_to all_contacts_path, alert: "You don't have permission to modify this address book."
  end

  def screening_policy_param
    raw = params[:call_screening_policy].to_s
    return nil if raw.blank? || raw == "inherit"
    Addressbook::CALL_SCREENING_POLICIES.include?(raw) ? raw : nil
  end

end
