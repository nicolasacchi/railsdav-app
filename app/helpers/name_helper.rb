module NameHelper
  # The name of a contact, or of a kept version of one, wherever the site says it.
  def contact_name(record)
    return t("contacts.detail.encrypted") if record.encrypted?

    shown_name(record.is_a?(ContactVersion) ? record.display_name : record.cached_display_name) || t("contacts.detail.nameless")
  end

  # A stored name the way people read it; nil when there is none. The "? " in front
  # of a caller nobody has verified is for phones, the site says it in words. Who has
  # no name is called by the number.
  def shown_name(stored)
    phone_text(AutoContact.verified_name(stored).strip).presence
  end
end
