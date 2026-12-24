module PhoneHelper
  # A number the way people here write and say it: "333 100 0792" for the
  # country the server assumes, "+44 20 7946 0958" for the others. What is no
  # valid number, or says more than that ("333 123 4567 int. 12"), is shown as it is
  # stored. Only for showing: links and copy buttons take the number itself.
  def phone_text(value)
    text = value.to_s.sub(/\Atel:/i, "")
    return text unless WrittenNumber.plain?(text)

    number = Phonelib.parse(text, Railsdav.phone_default_country)
    return text unless number.valid?

    number.country == Railsdav.phone_default_country ? number.national : number.international
  end

  # Whether anybody answers there: a number of some country, or a service number
  # (112, 1522), which Phonelib does not know. The same as Contacts::Problems.
  def callable_number?(value)
    text = WrittenNumber.clean(value)
    Phonelib.valid_for_country?(text, Railsdav.phone_default_country) || Phonelib.valid?(text) || text.match?(/\A1\d{2,5}\z/)
  end

  # The link that calls a number of a card; nil for one that is no good. A number
  # that has called is dialled whatever it looks like (#phone_href). Of a number
  # with an extension only the number is dialled: the call goes to whoever answers.
  def call_href(value)
    number = WrittenNumber.before_remark(value) || value
    phone_href(number) if callable_number?(number)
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
    text = WrittenNumber.before_remark(value) || value
    return unless WrittenNumber.plain?(text)

    number = Phonelib.parse(WrittenNumber.clean(text), Railsdav.phone_default_country)
    number if number.valid? && number.type.in?(%i[mobile fixed_or_mobile])
  end
end
