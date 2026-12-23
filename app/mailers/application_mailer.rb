class ApplicationMailer < ActionMailer::Base
  default from: -> { Railsdav.mailer_from }
  layout "mailer"

  private

  # Call +mail+ inside the block. A recipient without a choice of their own gets
  # the language of whoever caused the mail, which the delivery job carries along.
  def in_language_of(user, &block)
    I18n.with_locale(user&.locale || I18n.locale, &block)
  end
end
