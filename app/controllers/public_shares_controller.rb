class PublicSharesController < ApplicationController
  # Below this many people everybody is on the screen anyway.
  SEARCH_FROM = 10

  skip_before_action :require_login

  # The whole book as a file reads every card. Counted in memory, like the other
  # limits (config/initializers/rack_attack.rb).
  rate_limit to: 5, within: 1.minute, only: :show, if: -> { params[:download].present? && params[:contact].blank? },
             store: Rack::Attack.cache.store, with: -> { redirect_to public_share_path(params[:token]), alert: t("public_shares.show.wait") }

  def show
    @share = AddressbookShare.find_by!(token: params[:token])
    @addressbook = @share.addressbook
    return send_cards if params[:download].present?

    # People, not group cards.
    people = @addressbook.contacts.individuals.non_bootstrap
    @total = people.count
    @query = params[:q].to_s.strip
    # Unauthenticated: page it, so one request cannot make the server parse a
    # whole 10k-contact book.
    @pagy, contacts = pagy(search(people).display_order.order(:id))
    @people = contacts.map { |contact| [contact, (Vcard::Parser.parse(contact.vcard_data) unless contact.encrypted?)] }
  end

  private

  # Numbers, and names as the page shows them. The search of the contact list also
  # finds nicknames and groups: with it a stranger could ask who is in the one the
  # owner blocks.
  def search(people)
    query = ContactSearchNormalization.normalize(@query)
    return people if query.empty?

    people = people.unencrypted
    digits = ContactSearchNormalization.phone_digits(query)
    if digits.length >= 3 && query.match?(Contacts::Search::PHONE_PATTERN)
      return people.where("contacts.search_phone_digits LIKE ?", "%#{digits}%")
    end

    query.split.reduce(people) do |found, word|
      found.where("contacts.sort_name LIKE ? ESCAPE '!'", "%#{Contact.sanitize_sql_like(word, "!")}%")
    end
  end

  def send_cards
    people = Contacts::PublicCard.contacts(@addressbook)
    if params[:contact].present?
      contact = people.find_by!(uri: params[:contact].to_s)
      cards = Contacts::PublicCard.new(contact).vcard_data
      name = contact.cached_display_name.to_s.parameterize.presence || "contact"
    else
      # In batches: with their photos, all cards at once are a lot of memory.
      cards = people.select(:id, :encrypted, :vcard_data).find_each.map { |person| Contacts::PublicCard.new(person).vcard_data }.join
      name = @addressbook.uri
    end
    send_data cards, filename: "#{name}.vcf", type: "text/vcard"
  end
end
