class ContactsController < ApplicationController
  before_action :set_addressbook, except: [:index]
  before_action :set_contact, only: [:show, :edit, :update, :destroy, :export, :call_policy]
  before_action :require_writable_addressbook, only: [:new, :create, :edit, :update, :destroy]
  before_action :require_own_addressbook, only: :call_policy
  helper_method :contact_route_params, :writable_addressbook?, :nameless_card?, :editable_name, :call_choice

  FORM_FIELDS = %i[
    full_name first_name last_name name_prefix middle_name name_suffix nickname pronouns emails phones
    organization title role note birthday anniversary urls addresses impp social_profiles gender
  ].freeze
  RECENT_CALLS = 20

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

    # What happens when a contact calls is the business of the book's owner.
    own_book_ids = addressbooks_to_show.filter_map { |ab| ab.id if ab.user_id == current_user.id }

    # Group filtering
    groups = ContactGroup.where(addressbook_id: addressbook_ids)
    @groups = groups.without_call_choice.or(groups.where(addressbook_id: own_book_ids)).ordered.to_a
    @group_counts = ContactGroupMembership.joins(:contact)
      .where(contact_group_id: @groups.map(&:id)).merge(Contact.individuals)
      .group(:contact_group_id).count
    @selected_group_id = params[:group_id]&.to_i
    if @selected_group_id && @selected_group_id > 0
      scope = scope.joins(:contact_group_memberships)
                   .where(contact_group_memberships: { contact_group_id: @groups.map(&:id) & [@selected_group_id] })
    end

    @filters_calls = own_book_ids.any?
    @selected_calls = params[:calls].presence_in(Addressbook::CALL_SCREENING_POLICIES) if @filters_calls
    if @selected_calls
      scope = scope.where(id: Contacts::CallFilter.call(book_ids: own_book_ids, groups: @groups, policy: @selected_calls))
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
    @parsed_contacts = contacts.preload(:addressbook, :auto_contact, :contact_groups).map do |c|
      display = c.encrypted? ? nil : Vcard::Parser.parse(c.vcard_data)
      { contact: c, display: display, addressbook: ab_lookup[c.addressbook_id],
        call_mark: (call_mark(c) if own_book_ids.include?(c.addressbook_id)),
        search_context: matching_search_context(display, query_tokens, phone_queries) }
    end

    @grouped_contacts = @parsed_contacts.group_by do |item|
      first = item[:display]&.full_name&.strip&.first&.upcase || "#"
      first.match?(/[A-Z]/) ? first : "#"
    end
  end

  def show
    @display = @contact.encrypted? ? nil : Vcard::Parser.parse(@contact.vcard_data)
    @calls = owner_of_addressbook? ? @contact.contact_calls.recent.limit(RECENT_CALLS).to_a : []
    @group_names = group_names_shown
  end

  def new
    @contact = @addressbook.contacts.new
    @groups = groups_shown.ordered
  end

  def create
    raw = raw_vcard_param
    vcard_data = raw ? with_uid(raw) : Vcard::Parser.generate(contact_form_params)

    ticked = raw.nil? ? groups_shown.where(id: Array(params[:group_ids])).to_a : []
    vcard_data = Vcard::Parser.update_categories(vcard_data, names_without_card(ticked)) if ticked.any?
    vcard_data = with_hidden_groups_of(nil, vcard_data)

    @contact = @addressbook.contacts.new(uri: generate_uri, vcard_data: vcard_data)

    if (problem = unusable_card_reason(raw, require_identity: true) || unusable_call_choice_reason)
      @contact.errors.add(:base, problem)
    elsif save_contact(@contact) { announce_creation(ticked) }
      change_call_policy(submitted_call_choice)
      return redirect_to contact_page(@contact), notice: t(".created")
    end

    @display = Vcard::Parser.parse(vcard_data)
    @call_choice = submitted_call_choice.presence_in(CallingHelper::CHOICES)
    @groups = groups_shown.ordered
    render :new, status: :unprocessable_content
  end

  def edit
    if @contact.encrypted?
      return redirect_to contact_page(@contact),
                         alert: t("contacts.errors.encrypted_edit")
    end
    @display = Vcard::Parser.parse(@contact.vcard_data)
    @groups = groups_shown.ordered
  end

  def update
    # A web save would replace the ciphertext with plaintext while the row
    # stays flagged encrypted — the original would be lost for every device.
    if @contact.encrypted?
      return redirect_to contact_page(@contact),
                         alert: t("contacts.errors.encrypted_edit")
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
      vcard_data = Vcard::Parser.update_categories(vcard_data, kept | names_without_card(ticked))
    end
    vcard_data = with_hidden_groups_of(@contact.vcard_data, vcard_data)

    # Ticking a group can change what decides the calls, so this is read first.
    choice = changed_call_choice
    @contact.assign_attributes(vcard_data: vcard_data)

    if (problem = unusable_card_reason(raw, require_identity: false) || unusable_call_choice_reason)
      @contact.errors.add(:base, problem)
    elsif save_contact(@contact) { announce_update(ticked, unticked) }
      change_call_policy(choice)
      return redirect_to contact_page(@contact), notice: t(".updated")
    end

    # Fields filled from a rejected raw card would overwrite the contact as
    # soon as the user empties the raw box and saves again.
    @raw_vcard = raw
    @display = Vcard::Parser.parse(raw ? @contact.vcard_data_in_database : vcard_data)
    @call_choice = choice.presence_in(CallingHelper::CHOICES)
    @groups = groups_shown.ordered
    render :edit, status: :unprocessable_content
  end

  def destroy
    uri = @contact.uri
    @contact.destroy!
    @addressbook.record_sync_change!(uri: uri, change_type: "deleted")
    redirect_to all_contacts_path, notice: t(".deleted")
  end

  def call_policy
    choice = params[:policy].to_s
    problem =
      if @contact.encrypted?
        t("contacts.errors.encrypted_calls")
      elsif CallingHelper::CHOICES.exclude?(choice)
        t("contacts.errors.unknown_call_choice")
      end
    return redirect_to contact_page(@contact), alert: problem if problem

    change_call_policy(choice)
    redirect_to contact_page(@contact), notice: t(".saved", choice: t("calling.policies.#{call_choice(@contact)}"))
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
      redirect_to contact_page(@contact), alert: t(".unknown_format")
    end
  end

  private

  # The page was opened on an older version of the card. The form comes back
  # with the current one, next to whatever the user had entered.
  def render_edit_conflict
    @display = Vcard::Parser.parse(@contact.vcard_data)
    @groups = groups_shown.ordered
    opened = opened_card
    @unsaved_fields = unsaved_fields(opened)
    raw = raw_vcard_param
    @unsaved_raw = raw unless opened
    @contact.errors.add(:base, t("contacts.errors.changed_elsewhere"))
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
    fields = FORM_FIELDS.filter_map do |name|
      next unless submitted.key?(name)

      text = field_text(name, submitted[name])
      next if [@display, opened].compact.any? { |card| text == field_text(name, shown_value(card, name)) }

      [t("contacts.fields.#{name}"), text]
    end

    if group_changes.any?(&:any?)
      chosen = @groups.select { |group| Array(params[:group_ids]).include?(group.id.to_s) }
      current = @groups.map(&:id) & @contact.contact_group_ids
      fields << [t("contacts.fields.groups"), chosen.map(&:name).join(", ")] if chosen.map(&:id).sort != current.sort
    end
    choice = changed_call_choice
    if choice.in?(CallingHelper::CHOICES) && choice != call_choice(@contact)
      fields << [t("calling.heading"), t("calling.policies.#{choice}")]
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
        type = Vcard::Parser.address_type_option(address[:type]).downcase
        "#{t("contacts.address_types.#{type}")}: #{parts.join(", ")}" if parts.any?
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
      t("contacts.errors.raw_vcard_start") unless raw.strip.match?(/\ABEGIN:VCARD/i)
    elsif require_identity &&
          contact_form_params.to_h.slice("full_name", "first_name", "last_name", "organization").values.all?(&:blank?) &&
          Array(params[:emails]).all?(&:blank?) && Array(params[:phones]).all?(&:blank?)
      t("contacts.errors.nothing_entered")
    end
  end

  # The form's choice for calls; nil when it carries none, or when the book
  # belongs to somebody else.
  def submitted_call_choice
    params[:call_screening_policy].to_s.presence if owner_of_addressbook?
  end

  # nil unless the user picked something else than the page showed: a decision
  # made elsewhere since then must not be undone by saving the page.
  def changed_call_choice
    choice = submitted_call_choice
    choice if choice != (params[:shown_call_choice].presence_in(CallingHelper::CHOICES) || call_choice(@contact))
  end

  def unusable_call_choice_reason
    choice = submitted_call_choice
    t("contacts.errors.unknown_call_choice") if choice && CallingHelper::CHOICES.exclude?(choice)
  end

  # The choice that is marked as the contact's own on its page and in the form.
  def call_choice(contact)
    screening = contact.effective_screening
    screening.source == "contact" ? screening.policy : "inherit"
  end

  # What somebody chose for the contact or one of its groups (see
  # Contacts::CallFilter).
  def call_mark(contact)
    screening = contact.effective_screening
    screening.policy unless screening.automatic? || screening.source == "addressbook"
  end

  # Every change is pushed to callscreen, so an unchanged choice is left alone.
  # Picking the "screen" the server gave a new caller is a change: it makes it
  # the user's own.
  def change_call_policy(choice)
    return if choice.nil?
    return if choice == call_choice(@contact) && !@contact.effective_screening.automatic?

    Contacts::PolicyChange.call(contact: @contact, policy: choice)
  end

  # The groups the user ticked and unticked, against the boxes the page showed:
  # a list changed by a phone meanwhile is not the user's doing.
  def group_changes
    return [[], []] unless params.key?(:group_ids)

    chosen = Array(params[:group_ids]).map(&:to_i)
    shown = params.key?(:shown_group_ids) ? params[:shown_group_ids].to_s.split(",").map(&:to_i) : @contact.contact_group_ids
    groups = groups_shown.where(id: chosen | shown).to_a
    [groups.select { |group| (chosen - shown).include?(group.id) }, groups.select { |group| (shown - chosen).include?(group.id) }]
  end

  def groups_shown
    owner_of_addressbook? ? @addressbook.contact_groups : @addressbook.contact_groups.without_call_choice
  end

  def hidden_group_names
    owner_of_addressbook? ? [] : @addressbook.contact_groups.with_call_choice.pluck(:name)
  end

  # The groups the contact's card names and those whose own card lists it.
  def group_names_shown
    named = @display ? ContactGroup.labels(@display.categories) : []
    (named | @contact.contact_groups.ordered.pluck(:name)) - hidden_group_names
  end

  # A guest is not shown these groups, so a save of theirs neither takes the
  # contact out of one nor puts it in.
  def with_hidden_groups_of(stored, vcard_data)
    hidden = hidden_group_names
    return vcard_data if hidden.empty?

    before, after = [stored, vcard_data].map do |card|
      Vcard::Parser.categories(card.to_s).select { |name| hidden.include?(ContactGroup.label(name)) }
    end
    return vcard_data if before.sort == after.sort

    Vcard::Parser.update_categories(vcard_data, (Vcard::Parser.categories(vcard_data) - after) | before)
  end

  # A group with a card of its own keeps its members there, where a phone reads
  # and edits them; only the others are named in the contact's card.
  def names_without_card(groups)
    groups.reject { |group| group.cards.any? }.map(&:name)
  end

  def announce_creation(ticked)
    @addressbook.record_sync_change!(uri: @contact.uri, change_type: "created")
    update_group_cards(ticked, [])
  end

  # Clients are told only when the card is another one than before.
  def announce_update(ticked, unticked)
    @addressbook.record_sync_change!(uri: @contact.uri, change_type: "modified") if @contact.saved_change_to_etag?
    update_group_cards(ticked, unticked)
  end

  def update_group_cards(ticked, unticked)
    ticked.each { |group| group.enlist!(@contact) }
    # The save may have removed a group whose last member this was.
    unticked.each { |group| ContactGroup.find_by(id: group.id)&.unlist!(@contact) }
    @contact.contact_groups.reset
  end

  # The block runs in the transaction of a successful save.
  # A raw card can carry a UID another contact in this book already uses.
  def save_contact(contact)
    contact.transaction do
      contact.save.tap { |saved| yield if saved && block_given? }
    end
  rescue ActiveRecord::RecordNotUnique
    contact.errors.add(:base, t("contacts.errors.duplicate_uid"))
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

    redirect_to all_contacts_path, alert: t("contacts.errors.not_writable")
  end

  def require_own_addressbook
    raise ActiveRecord::RecordNotFound unless owner_of_addressbook?
  end
end
