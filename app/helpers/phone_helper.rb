module PhoneHelper
  # A number the way people here write and say it: "333 100 0792" for the
  # country the server assumes, "+44 20 7946 0958" for the others. What is no
  # valid number is shown as it is stored. Only for showing: links and copy
  # buttons take the number itself.
  def phone_text(value)
    text = value.to_s.sub(/\Atel:/i, "")
    number = Phonelib.parse(text, Railsdav.phone_default_country)
    return text unless number.valid? && number.extension.blank?

    number.country == Railsdav.phone_default_country ? number.national : number.international
  end

  # Only a mobile phone has WhatsApp and gets messages: nil for the others.
  def whatsapp_href(value)
    number = mobile_number(value)
    "https://wa.me/#{number.e164.delete("+")}" if number
  end

  def sms_href(value)
    number = mobile_number(value)
    "sms:#{number.e164}" if number
  end

  private

  def mobile_number(value)
    # As vCard 4.0 writes it: "tel:+39-333-1000792;ext=1".
    number = Phonelib.parse(value.to_s.sub(/\Atel:/i, "").sub(/;.*\z/m, ""), Railsdav.phone_default_country)
    number if number.valid? && number.type.in?(%i[mobile fixed_or_mobile])
  end
end
