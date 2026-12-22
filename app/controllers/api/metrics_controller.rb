module Api
  # Observability surface for callscreen (or a monitoring scrape). Bearer-gated
  # like the rest of the internal API. Every count reads a whole table or index:
  # poll it at a monitoring interval, not once per call.
  class MetricsController < BaseController
    before_action :require_shared_token!
    def show
      render json: {
        ok: true,
        users: User.count,
        addressbooks: Addressbook.count,
        contacts: {
          total: Contact.count,
          individuals: Contact.individuals.count,
          encrypted: Contact.encrypted.count
        },
        phone_numbers: ContactPhoneNumber.count,
        spam: {
          total: SpamNumber.count,
          active: SpamNumber.active.count
        }
      }
    end
  end
end
