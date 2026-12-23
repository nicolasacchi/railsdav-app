class ContactEmail < ApplicationRecord
  belongs_to :contact

  # The address as it is compared; nil for text that is no e-mail address.
  def self.normalize(value)
    address = value.to_s.strip.sub(/\Amailto:/i, "").downcase
    address if address.match?(URI::MailTo::EMAIL_REGEXP)
  end
end
