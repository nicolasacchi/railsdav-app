class ContactsController < ApplicationController
  include FindsContact
  include RemembersWayBack

  before_action :set_addressbook
  before_action :set_contact, only: [:show, :edit, :update, :destroy, :export, :call_policy]
  before_action :require_writable_addressbook, only: [:new, :create, :edit, :update, :destroy]
  before_action :require_own_addressbook, only: :call_policy
  before_action :note_where_from, only: [:show, :new, :edit]
  helper_method :nameless_card?, :editable_name, :call_choice, :chosen_picture, :contacts_with_numbers, :way_back, :unusable_value?

  FORM_FIELDS = %i[
    full_name first_name last_name name_prefix middle_name name_suffix nickname pronouns emails phones
    organization title role note birthday anniversary urls addresses impp social_profiles gender
  ].freeze
  # The least a value typed into the form must have.
  VALUE_SHAPES = { phones: /\d/, emails: /\A[^\s@<>,;]+@[^\s@<>,;]+\.[^\s@<>,;.]{2,}\z/ }.freeze

  # The address of a new contact that was refused. The browser asks for it again on
  # a step back; the form there offers what was typed.
  def index
    flash.keep
    redirect_to new_addressbook_contact_path(@addressbook.uri, **contact_route_params(@addressbook))
  end

  def show
    @display = @contact.encrypted? ? nil : Vcard::Parser.parse(@contact.vcard_data)
    @calls = owner_of_addressbook? ? @contact.contact_calls.recent.to_a : []
    @group_names = group_names_shown
    @groups = groups_shown.ordered.to_a
    @books = other_writable_books
  end

  def new
    # The form asks whether the numbers typed so far are saved already.
    return render(partial: "contacts/already_saved", locals: { numbers: Array(params[:check]), except: params[:except] }) if params.key?(:check)

    @contact = @addressbook.contacts.new
    @groups = groups_shown.ordered
    given = handed_over_fields
    @display = Vcard::Parser.parse(Vcard::Parser.generate(given)) if given.any?
  end

  def create
    raw = raw_vcard_param
    vcard_data = raw ? with_uid(raw) : with_submitted_photo(Vcard::Parser.generate(contact_form_params.to_h))

    ticked = raw.nil? ? groups_shown.where(id: Array(params[:group_ids])).to_a : []
    vcard_data = Vcard::Parser.update_categories(vcard_data, names_without_card(ticked)) if ticked.any?
    vcard_data = with_hidden_groups_of(nil, vcard_data)

    @contact = @addressbook.contacts.new(uri: generate_uri, vcard_data: vcard_data)

    if (problem = unusable_card_reason(raw, vcard_data) || hidden_group_reason(vcard_data) || unusable_call_choice_reason || @photo_problem)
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
    vcard_data = raw || with_submitted_photo(form.empty? ? @contact.vcard_data : Vcard::Parser.merge_form(@contact.vcard_data, form))

    ticked, unticked = raw.nil? ? group_changes : [[], []]
    if ticked.any? || unticked.any?
      kept = Vcard::Parser.categories(vcard_data).reject { |name| unticked.map(&:name).include?(ContactGroup.label(name)) }
      vcard_data = Vcard::Parser.update_categories(vcard_data, kept | names_without_card(ticked))
    end
    vcard_data = with_hidden_groups_of(@contact.vcard_data, vcard_data)

    # Ticking a group can change what decides the calls, so this is read first.
    choice = changed_call_choice
    stored = @contact.vcard_data
    @contact.assign_attributes(vcard_data: vcard_data)

    if (problem = unusable_card_reason(raw, vcard_data, stored: stored) || hidden_group_reason(vcard_data) || unusable_call_choice_reason || @photo_problem)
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
  rescue ActiveRecord::StaleObjectError
    @contact.reload
    render_edit_conflict
  end

  def destroy
    @contact.transaction do
      @contact.destroy!
      @addressbook.record_sync_change!(uri: @contact.uri, change_type: "deleted")
    end
    # Lets the message offer to take it back; the trash belongs to the owner.
    flash[:undo_version_id] = @contact.deletion_version&.id if owner_of_addressbook?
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
    flash[:undo_path] = helpers.undo_decision_path(@contact)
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
      send_data @contact.vcard_data, filename: Contacts::Exporter.filename(@contact.cached_display_name, "vcf"), type: "text/vcard"
    when "csv"
      send_data Contacts::Exporter.to_csv([ @contact ]), filename: Contacts::Exporter.filename(@contact.cached_display_name, "csv"), type: "text/csv"
    when "json"
      send_data Contacts::Exporter.to_json([ @contact ]), filename: Contacts::Exporter.filename(@contact.cached_display_name, "json"), type: "application/json"
    else
      redirect_to contact_page(@contact), alert: t(".unknown_format")
    end
  end

  private

  # Other pages start a contact with what they know: fields as the form sends
  # them, or ?phone= and ?name=.
  def handed_over_fields
    given = contact_form_params.to_h.compact_blank
    first_name, last_name = params[:name].to_s.split(" ", 2)
    given["first_name"] ||= first_name if first_name
    given["last_name"] ||= last_name if last_name

    phones = Array(given["phones"]) + [params[:phone].to_s].compact_blank
    if phones.any?
      given["phones"] = phones.map do |phone|
        phone.is_a?(Hash) ? phone : { "type" => helpers.sms_href(phone) ? "CELL" : "OTHER", "value" => phone }
      end
    end
    given
  end

  # Contacts in the user's own books that have one of these numbers.
  def contacts_with_numbers(numbers, except: nil)
    e164 = numbers.first(20).filter_map do |value|
      number = Phonelib.parse(WrittenNumber.before_remark(value) || value.to_s, Railsdav.phone_default_country)
      number.e164 if number.valid?
    end
    return [] if e164.empty?

    Contact.joins(:contact_phone_numbers).where(contact_phone_numbers: { e164: e164 }, addressbook_id: current_user.addressbooks.select(:id))
           .where.not(id: except).distinct.preload(:addressbook).limit(3).to_a
  end

  # The books the contact can be moved or copied to.
  def other_writable_books
    shared = current_user.accepted_addressbook_shares.where(permission: "write").preload(addressbook: :user).map(&:addressbook)
    (current_user.addressbooks.to_a + shared).reject { |book| book.id == @addressbook.id || book.encryption_enabled? }
  end

  # Remembers the page that led to the contact, such as the list with its
  # filters, while the user goes from one page of the contact to another.
  def note_where_from
    return if turbo_frame_request?
    return session.delete(:way_back) if request.referer.blank?

    page = page_before
    session[:way_back] = [page.path, page.section] if page && (page.section != :contacts || page.controller == "contact_lists")
  end

  # [path, section of the navigation it belongs to]
  def way_back
    session[:way_back] || [all_contacts_path, :contacts]
  end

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
      next if [@display, opened].compact.any? { |card| text == field_text(name, shown_value(card, name, submitted[name])) }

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

  # What the form shows for the card, in the shape of what was +submitted+: a
  # list of values, or of values with their label.
  def shown_value(card, name, submitted)
    case name
    when :full_name then editable_name(card)
    when :emails, :phones, :urls
      labelled = submitted.first.is_a?(Hash)
      card.public_send(name).map { |entry| labelled ? { type: entry[:label], value: entry[:value] } : entry[:value] }
    else card.public_send(name)
    end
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
      value.filter_map do |entry|
        next one_line(entry).presence unless entry.is_a?(Hash)

        type, text = entry.symbolize_keys.values_at(:type, :value).map { |part| one_line(part) }
        "#{helpers.value_label(name, type)}: #{text}" if text.present?
      end.join("\n")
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

  # +stored+: the card before an edit. What was in it already never stops a save:
  # phones store strange things, and cards that say nothing.
  def unusable_card_reason(raw, vcard_data, stored: nil)
    return (t("contacts.errors.raw_vcard_start") unless raw.strip.match?(/\ABEGIN:VCARD/i)) if raw

    before = Vcard::Parser.parse(stored)
    # The parser takes an e-mail, a number or a company for a missing name.
    if Vcard::Parser.parse(vcard_data).full_name.blank? && (before.nil? || before.full_name.present?)
      return t("contacts.errors.nothing_entered")
    end

    form = contact_form_params.to_h
    @unusable_values = VALUE_SHAPES.to_h do |field, shape|
      typed = Vcard::Parser.labelled_entries(form[field.to_s]).map { |entry| one_line(entry[:value]) }
      known = before ? before.public_send(field).map { |entry| one_line(entry[:value]) } : []
      # The page for wrong numbers takes no other wrong one, unless the user insists.
      callable_only = field == :phones && params[:callable_only] == "1"
      [field, (typed - known).reject { |value| value.match?(shape) && (!callable_only || helpers.callable_number?(value)) }]
    end
    t("contacts.errors.unusable_values") if @unusable_values.values.any?(&:any?)
  end

  # Whether the form comes back because of this value.
  def unusable_value?(field, value)
    @unusable_values.present? && @unusable_values.fetch(field, []).include?(one_line(value))
  end

  # A guest's card must not stand for a group that decides calls: who is on it
  # would be blocked or let through.
  def hidden_group_reason(vcard_data)
    t("contacts.errors.hidden_group") if !owner_of_addressbook? && @addressbook.deciding_group_named_by?(vcard_data)
  end

  # The card with the picture that was chosen on the form, or without the one it
  # had. A picture that cannot be used is reported, and the rest of the form kept.
  def with_submitted_photo(card)
    if (photo = Contacts::Photo.submitted(file: params[:photo], data_url: params[:photo_data]))
      photo.put_on(card)
    elsif params[:remove_photo] == "1"
      Vcard::Parser.remove_photo(card)
    else
      card
    end
  rescue Contacts::Photo::Unusable => e
    @photo_problem = e.message
    card
  end

  # The picture a form that comes back still carries.
  def chosen_picture
    data_url = params[:photo_data].to_s
    data_url if Contacts::Photo.data_url?(data_url)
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

  # Every change is pushed to callscreen, so an unchanged choice is left alone.
  # About a caller who waits for a decision even the same choice is one.
  def change_call_policy(choice)
    return if choice.nil?
    waiting = @contact.auto_contact.present? && choice != Contacts::PolicyChange::INHERIT
    return if choice == call_choice(@contact) && !waiting

    # The history tells of it. A decision about a caller leaves a version by itself.
    @contact.keep_version! unless @contact.previously_new_record? || waiting
    @contact = Contacts::PolicyChange.decide(contact: @contact, policy: choice)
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
      # Changed or deleted while this request waited for the database.
      if contact.persisted? && !Contact.exists?(id: contact.id, etag: contact.etag_in_database)
        raise ActiveRecord::StaleObjectError.new(contact, "update")
      end

      contact.save.tap { |saved| yield if saved && block_given? }
    end
  rescue ActiveRecord::RecordNotUnique
    contact.errors.add(:base, t("contacts.errors.duplicate_uid"))
    false
  end

  def contact_form_params
    params.permit(
      :full_name, :first_name, :last_name, :middle_name, :name_prefix, :name_suffix,
      :nickname, :pronouns, :gender, :role,
      :organization, :title, :note, :birthday, :anniversary, :photo_url,
      emails: entry_filter(:emails), phones: entry_filter(:phones), urls: entry_filter(:urls),
      addresses: [:type, :street, :city, :state, :zip, :country],
      impp: [:type, :value],
      social_profiles: [:type, :value]
    )
  end

  # The form sends each number with its type; other clients send a plain list.
  def entry_filter(name)
    list = params[name]
    list.is_a?(Array) && list.any?(ActionController::Parameters) ? [:type, :value] : []
  end

  def generate_uri
    "#{SecureRandom.uuid}.vcf"
  end
end
