module ContactVersionsHelper
  # Takes back the decision about a caller that was just made on +contact+; nil
  # when there was none, or nothing was kept of it. Not once the contact has another
  # choice for calls: ?undo= says when this one was made.
  def undo_decision_path(contact)
    version = contact.decision_version or return

    restore_version_addressbook_contact_path(contact.addressbook.uri, contact.uri, version_id: version.id, undo: choice_mark(contact))
  end

  def choice_mark(contact)
    contact.call_screening_policy_set_at&.utc&.iso8601(6) || "none"
  end

  # Tells people of the same name apart. Reads the card, so only for rows shown.
  def version_hint(version)
    return if version.encrypted?

    %w[TEL EMAIL].lazy.filter_map { |name| Vcard::Parser.property_values(version.vcard_data, name).find(&:present?) }.first
  end

  # "da un telefono", with the name of whoever did it when it was somebody else.
  def version_origin(version)
    source = t("contact_versions.sources.#{version.source}")
    return source if version.user.nil? || version.user == current_user

    t("contact_versions.by_user", source: source, username: version.user.username)
  end

  # One change: "Numero aggiunto" and the number. +old+ is only there when +new+
  # took its place.
  VersionLine = Data.define(:text, :old, :new)
  VERSION_ICONS = { "web" => "globe", "dav" => "smartphone", "import" => "upload", "merge" => "users", "restore" => "undo", "server" => "settings" }.freeze

  def version_icon(version)
    icon(VERSION_ICONS.fetch(version.source), size: 18)
  end

  def version_lines(change)
    return [version_line(change.field, nil, nil, "changed")] if change.field == :other
    return [version_line(:photo, nil, nil, version_event(change.old, change.new))] if change.field == :photo
    return [type_line(change)] if change.of
    return [call_choice_line(change)] if change.field == :call_choice
    return [verified_line(change)] if change.field == :name && shown_name(change.old) == shown_name(change.new)

    several = ContactVersion::Changes::LISTS.include?(change.field) || change.field.in?(%i[addresses groups note])
    before, after = [change.old, change.new].map { |text| several ? text.to_s.lines(chomp: true) : [text].compact }
    gone, added = (before - after).compact_blank, (after - before).compact_blank
    return [version_line(change.field, gone.first, added.first, "changed")] if gone.one? && added.one? && change.field != :groups

    gone.map { |text| version_line(change.field, nil, text, "removed") } + added.map { |text| version_line(change.field, nil, text, "added") }
  end

  private

  def version_event(old, new)
    return "changed" if old && new

    old ? "removed" : "added"
  end

  def type_line(change)
    list = ContactVersion::Changes::TYPES.key(change.field)
    old, new = [change.old, change.new].map { |type| value_label(list, type) }
    VersionLine.new(text: t("contact_versions.changes.#{change.field}.changed", of: list == :phones ? phone_text(change.of) : change.of), old: old, new: new)
  end

  def call_choice_line(change)
    old, new = [change.old, change.new].map { |choice| t("calling.policies.#{choice || "inherit"}") }
    VersionLine.new(text: t("contact_versions.changes.call_choice.changed"), old: old, new: new)
  end

  # Only the mark of an unverified caller came or went.
  def verified_line(change)
    event = change.new.to_s.start_with?(AutoContact::UNVERIFIED_PREFIX) ? "unverified" : "verified"
    version_line(:name, nil, change.new, event)
  end

  def version_line(field, old, new, event)
    old, new = [old, new].map do |text|
      case field
      when :name, :structured_name then shown_name(text)
      when :phones then phone_text(text) if text
      when :birthday, :anniversary then format_vcard_date(text) if text
      else text
      end
    end
    VersionLine.new(text: t("contact_versions.changes.#{field}.#{event}"), old: old, new: new)
  end
end
