module TidyHelper
  JOB_ICONS = { duplicates: "users", empty: "trash", unnamed: "tag", bad_number: "phone" }.freeze

  # What there is to do and what is gained, in one sentence.
  def job_text(job, size)
    return t("tidy.jobs.#{job}.text", count: size, number: number_with_delimiter(size)) unless job == :duplicates

    t("tidy.jobs.duplicates.text", count: @people, number: number_with_delimiter(@people),
      before: number_with_delimiter(@card_count), after: number_with_delimiter(@cards_after))
  end

  def job_path(job)
    job == :duplicates ? duplicates_path : tidy_cards_path(problem: job)
  end

  def card_title(contact)
    contact.cached_display_name.presence || t("tidy.cards.unnamed_card")
  end

  # Which book a card is in, for somebody who has several.
  def card_book(contact)
    contact.addressbook.displayname if @own_books.many?
  end

  # What else tells whose card it is. Wrong numbers have their field below.
  def card_details(contact, card)
    known = card ? [*card.emails.pluck(:value), *(card.phones.map { |phone| phone_text(phone[:value]) } if @problem != :bad_number), card.organization] : []
    [*known.compact_blank.excluding(contact.cached_display_name).first(3), card_book(contact)].compact.join(" · ")
  end
end
