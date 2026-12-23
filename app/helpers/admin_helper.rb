module AdminHelper
  # "15.234 contatti"
  def admin_count(what, count)
    t("admin.counts.#{what}", count: count, number: number_with_delimiter(count))
  end

  # "oggi alle 14:30", "ieri alle 9:05", "3 nov 2025"; the exact time on hover.
  def admin_day(time)
    return t("admin.never") unless time

    local = time.in_time_zone
    today = Time.zone.today
    text =
      case local.to_date
      when today then t("admin.today", time: l(local, format: "%-H:%M"))
      when today - 1 then t("admin.yesterday", time: l(local, format: "%-H:%M"))
      else l(local.to_date, format: local.year == today.year ? "%-d %b" : "%-d %b %Y")
      end
    tag.time(text, datetime: local.iso8601, title: admin_time(time))
  end

  # A field of the kit with its label, its hint and what is wrong with it.
  # +type+ is a method of the form builder.
  def admin_field(form, attribute, type, label: nil, hint: nil, **options)
    errors = form.object.errors.full_messages_for(attribute)
    hint_id = "#{attribute}-hint" if hint
    error_id = "#{attribute}-error" if errors.any?
    options[:aria] = { describedby: [hint_id, error_id].compact.join(" ").presence, invalid: errors.any? || nil }
    options[:class] ||= "input"

    tag.div(class: "field") do
      safe_join([
        form.label(attribute, label, class: "field__label"),
        form.public_send(type, attribute, **options),
        (tag.span(hint, class: "field__hint", id: hint_id) if hint),
        (tag.span(errors.to_sentence, class: "field__error", id: error_id) if errors.any?)
      ].compact)
    end
  end

  # A command for the server's console, ready to be copied.
  def admin_command(text)
    tag.div(class: "admin-command") do
      tag.code(text) + render("shared/copy_button", text: text, label: t("admin.copy_command"))
    end
  end

  # Who said that a number is spam, in words.
  def spam_source(source)
    name = source.delete_prefix("feed:")
    return t("admin.spam_sources.list", name: name.tr("_", " ")) if source.start_with?("feed:") && name != "callscreen_auto"

    t("admin.spam_sources.#{name}")
  end

  # Everything that goes with the account, before it is deleted.
  def user_deletion_warning(user, books:, contacts:, guests:)
    lines = [t("admin.users.show.delete_confirm", username: user.username,
               books: admin_count(:books, books), contacts: admin_count(:contacts, contacts))]
    lines << t("admin.users.show.delete_guests", count: guests) if guests.positive?
    lines += user.owned_families.map { |family| t("admin.users.show.delete_family", family: family.name) }
    lines << t("admin.users.show.delete_final")
    lines.join(" ")
  end
end
