# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc, :q,
  # The token of a mailed address book invitation, on its way to the registration form.
  :invitation,
  # Contact data: caller numbers on every lookup, whole cards on every save.
  # The name and address patterns are anchored so that username, displayname
  # and addressbook ids stay readable.
  :phone, :photo, :vcard, :note, :birthday, :anniversary, :organization, :summary, :nickname, :impp, :social_profile,
  /\A(?:full|first|last|middle|caller)_name\z/, /\Aaddress(?:es)?\z/,
  # "check" holds the numbers typed into the form of a contact, "return_to" the
  # list with what was searched in it.
  /\A(?:name|title|role|gender|pronouns|urls|check|return_to|call_url|group|new_group|group_name)\z/
]

# Links whose secret is part of the path. The filter above covers parameters and
# query strings, but the paths of requests and redirects are logged as they are.
secret_paths = "(?:join|invitations|password/reset|s)/"
Rails.application.config.filter_redirect << %r{\A\w+://[^/]+/#{secret_paths}}
ActiveSupport.on_load(:action_dispatch_request) do
  prepend(Module.new do
    define_method(:filtered_path) { super().sub(%r{\A(/+#{secret_paths})[^/?]+}, '\1[FILTERED]') }
  end)
end
