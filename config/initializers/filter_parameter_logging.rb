# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc, :q,
  # Contact data: caller numbers on every lookup, whole cards on every save.
  # The name and address patterns are anchored so that username, displayname
  # and addressbook ids stay readable.
  :phone, :vcard, :note, :birthday, :anniversary, :organization, :summary, :nickname, :impp, :social_profile,
  /\A(?:full|first|last|middle|caller)_name\z/, /\Aaddress(?:es)?\z/
]
