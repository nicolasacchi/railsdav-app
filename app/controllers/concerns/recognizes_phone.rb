# Which kind of phone the browser runs on.
module RecognizesPhone
  extend ActiveSupport::Concern

  included do
    helper_method :phone_of_browser
  end

  private

  # nil on a computer, and on an iPad, which says it is a Mac.
  def phone_of_browser
    case request.user_agent
    when /iPhone|iPad|iPod/ then "iphone"
    when /Android/ then "android"
    end
  end
end
