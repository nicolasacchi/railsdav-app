# What a phone number says about itself: a landline of which city, a mobile, a
# country abroad. Read from the numbering plans that come with phonelib, so
# nothing leaves the server.
module NumberInfo
  KINDS = {
    fixed_line: "landline",
    mobile: "mobile",
    toll_free: "toll_free",
    premium_rate: "premium_rate",
    shared_cost: "shared_cost",
    voip: "voip"
  }.freeze
  SEPARATOR = " · ".freeze

  class << self
    # nil for a number that is not valid, or when there is nothing to say.
    def describe(e164, locale: I18n.locale)
      number = Phonelib.parse(e164)
      return unless number.valid?

      country = number.valid_country
      country_name = translated("countries", country, locale)
      # An international freephone number (+800) belongs to no country.
      home = country == Railsdav.phone_default_country || (country_name.nil? && number.type == :toll_free)
      parts = home ? [kind(number, locale), place(number, locale)] : [I18n.t("number_info.abroad", locale: locale), country_name]
      parts.compact.join(SEPARATOR).presence
    end

    private

    def kind(number, locale)
      key = KINDS[number.type]
      I18n.t("number_info.kinds.#{key}", locale: locale) if key
    end

    def place(number, locale)
      name = number.geo_name
      translated("places", name, locale) || name if name
    end

    # Fetched as a whole table: a place name may contain the "." that separates keys.
    def translated(table, name, locale)
      I18n.t("number_info.#{table}", locale: locale)[name.to_sym]
    end
  end
end
