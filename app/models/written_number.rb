# A phone number as people and phones write it: "333 123 4567 int. 12",
# "tel:+39-333-1234567;ext=12". Phonelib leaves out letters and takes the digits
# behind them for more of the number.
module WrittenNumber
  # Separators people type in phone numbers, but not "*", "#" or letters: the
  # number may come from someone else's card, and a tap must not dial a USSD code.
  PLAIN = %r{\A\(?\+?[\d\p{Space}\p{Pd}()./]+\z}
  WITH_REMARK = %r{\A(?<number>\(?\+?[\d\p{Space}\p{Pd}()./]*\d\)?)}
  # What only an extension begins with, and its digits: all before it is the number.
  EXTENSION = /\A\p{Space}*[,;(]?\p{Space}*(?:(?:int(?:erno)?|ext(?:ension)?|x|w|p)[.:=\p{Space}]*|[#,;]\p{Space}*)\d/i
  # "333 123 4567 2 piano": the last digits may belong to the remark.
  LAST_DIGITS = /[^\d]\d{1,2}\)?\z/

  # Without the marks that phones add around a number.
  def self.clean(value)
    value.to_s.gsub(/\p{Cf}/, "").strip.sub(/\Atel:/i, "")
  end

  def self.plain?(value)
    clean(value).match?(PLAIN)
  end

  # The number in front of an extension or a remark; nil without either, and when
  # it is not clear where the number ends.
  def self.before_remark(value)
    text = clean(value)
    return if text.match?(PLAIN)

    number = text[WITH_REMARK, :number]
    return unless number && valid?(number)
    return number if text.delete_prefix(number).match?(EXTENSION)

    shorter = number.sub(LAST_DIGITS, "")
    number if shorter == number || !valid?(shorter)
  end

  def self.valid?(text)
    Phonelib.parse(text, Railsdav.phone_default_country).valid?
  end
  private_class_method :valid?
end
