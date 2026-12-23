class PagesController < ApplicationController
  skip_before_action :require_login

  def home
    return unless current_user

    # "/" only forwards logged-in users: a message set on the way here (a
    # refused admin page) still has to reach the page they land on.
    flash.keep
    redirect_to all_contacts_path
  end

  def terms; end
  def privacy; end
  def cookies; end
end
