module ContactVersionsHelper
  def version_name(version)
    return t("contact_versions.encrypted") if version.encrypted?

    name = version.display_name.presence or return t("contact_versions.unnamed")
    name.match?(/\A\+\d+\z/) ? phone_text(name) : name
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

  def version_line(field, old, new, event)
    old, new = [old, new].map do |text|
      case field
      when :phones then phone_text(text) if text
      when :birthday, :anniversary then format_vcard_date(text) if text
      else text
      end
    end
    VersionLine.new(text: t("contact_versions.changes.#{field}.#{event}"), old: old, new: new)
  end
end
