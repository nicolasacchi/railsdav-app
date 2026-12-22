module Railsdav
  class << self
    def site_name
      ENV.fetch("SITE_NAME", "Contacts")
    end

    def site_url
      ENV.fetch("SITE_URL", "http://localhost:3000")
    end

    def allow_registration?
      ENV.fetch("ALLOW_REGISTRATION", "false") != "false"
    end

    def mailer_from
      ENV.fetch("MAILER_FROM", "noreply@example.com")
    end

    # Address printed on the legal pages; the sender address is often a
    # no-reply mailbox nobody reads.
    def contact_email
      ENV["CONTACT_EMAIL"].presence || mailer_from
    end

    # Country assumed for a phone number written without a country code.
    def phone_default_country
      ENV.fetch("PHONE_DEFAULT_COUNTRY", "IT")
    end

    # Group (vCard CATEGORIES) that auto-captured unknown callers are filed under.
    def caller_group_name
      ENV.fetch("AUTO_CALLER_GROUP_NAME", "Unknown callers")
    end

    # Group that contacts copied from a family member are filed under.
    def family_group_name
      ENV.fetch("FAMILY_GROUP_NAME", "Shared by family")
    end
  end
end
