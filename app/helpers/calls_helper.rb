module CallsHelper
  OUTCOME_ICONS = {
    "completed" => "voicemail", "voicemail" => "voicemail", "legit" => "phone-incoming",
    "uncertain" => "info", "unknown" => "phone-missed", "spam" => "ban", "failed" => "alert-triangle"
  }.freeze

  # What there is to say about an online lookup. +state+ is a key of
  # auto_contacts.lookup.states, or "none" when there is nothing to say. The rest
  # is empty unless something was found, now or in an earlier lookup; +repeat+ is
  # the state of a later one that brought nothing.
  Lookup = Struct.new(:state, :found, :repeat, :uncertain, :headline, :note, :facts, :website, :sources, keyword_init: true)

  # "Oggi", "Ieri", "Lunedì 21 dicembre"; the year only when it is not this one.
  def call_day_heading(date)
    today = Time.zone.today
    return t("calls.today") if date == today
    return t("calls.yesterday") if date == today - 1

    l(date, format: t(date.year == today.year ? "calls.formats.day" : "calls.formats.day_with_year")).upcase_first
  end

  # The same inside a sentence, with the time: "ieri alle 18:20".
  def call_moment(time)
    today = Time.zone.today
    key = { today => "today", today - 1 => "yesterday" }.fetch(time.to_date) { time.year == today.year ? "day" : "day_with_year" }
    time_tag(time, l(time, format: t("calls.moments.#{key}")))
  end

  def call_outcome_icon(status)
    icon(OUTCOME_ICONS.fetch(status, "phone"), size: 16)
  end

  # Without the mark that tells phones that nobody has verified the name.
  def caller_name(contact)
    readable_name(contact.cached_display_name) || t("calls.unnamed")
  end

  def unverified_name?(contact)
    contact.cached_display_name.to_s.start_with?(AutoContact::UNVERIFIED_PREFIX)
  end

  # Whom a decision is about: the name the user gave, else the one the caller
  # said, else the one of the card, else the number.
  def caller_title(auto_contact)
    said = auto_contact.declared_name if auto_contact.caller? && !auto_contact.edited_by_user?
    readable_name(said) || readable_name(auto_contact.contact.cached_display_name) || phone_text(auto_contact.phone)
  end

  # The address of the last call in the app that answered it.
  def last_call_url(auto_contact)
    auto_contact.contact.contact_calls.find { |call| call.call_ref == auto_contact.last_call_ref }&.url
  end

  # The answer comes from web pages anybody can write: every value may be
  # missing, of another type or hostile.
  def caller_lookup(auto_contact)
    data = auto_contact.enrichment.is_a?(Hash) ? auto_contact.enrichment : {}
    state = lookup_state(auto_contact, data)
    return Lookup.new(state: state, found: false) unless state == "found" || data["found"] == true

    texts = data.select { |_, value| value.is_a?(String) && value.present? }
    sources = data["sources"].is_a?(Array) ? data["sources"] : []
    # "Corriere" reads "corriere" after the name; "ASL" stays.
    category = texts["category"]&.sub(/\A\p{Lu}(?=\p{Ll})/, &:downcase)
    Lookup.new(
      state: state, found: true, repeat: repeat_state(state, data["last_attempt"]), uncertain: data["not_applied_reason"] == "low_confidence",
      headline: [texts["name"] || texts["organization"], category].compact.join(", ").presence,
      note: (data["not_applied_reason"].presence_in(%w[low_confidence edited]) || "other" if data["applied"] == false),
      facts: lookup_facts(texts, data["confidence"]), website: texts["website"],
      sources: sources.grep(String).compact_blank.first(5)
    )
  end

  # Only a literal web address becomes a link, named after its site.
  def web_link(address)
    return address unless address.start_with?("http://", "https://")

    site = address[%r{\Ahttps?://(?:www\.)?([^/?#]+)}, 1] || address
    link_to site, address, target: "_blank", rel: "noopener noreferrer nofollow", title: address
  end

  private

  def readable_name(name)
    name = AutoContact.verified_name(name).strip
    return if name.empty?

    name.match?(/\A\+?[\d\s]+\z/) ? phone_text(name) : name
  end

  def lookup_state(auto_contact, data)
    case auto_contact.enrichment_status
    when "pending" then auto_contact.lookup_in_progress? ? "pending" : "failed"
    when "failed" then data["failure"] == Contacts::CallerEnrichment::NO_CREDIT ? "paused" : "failed"
    when "skipped" then data["reason"] == "daily_limit" ? "daily_limit" : "none"
    else auto_contact.enrichment_status
    end
  end

  def repeat_state(state, last_attempt)
    return state if state.in?(%w[failed paused])

    outcome = last_attempt["outcome"] if last_attempt.is_a?(Hash)
    { "not_found" => "nothing_new", "daily_limit" => "daily_limit" }.fetch(outcome, "failed") if outcome
  end

  def lookup_facts(texts, confidence)
    facts = %w[organization address summary].filter_map { |key| [key, texts[key]] if texts[key] }
    facts.shift if facts.first&.first == "organization" && texts["name"].in?([nil, texts["organization"]])
    if confidence.is_a?(Numeric)
      certainty = confidence >= 0.8 ? "high" : (confidence >= Contacts::CallerEnrichment::MIN_CONFIDENCE ? "medium" : "low")
      facts << ["certainty", t("auto_contacts.lookup.certainties.#{certainty}")]
    end
    facts
  end
end
