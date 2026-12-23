# The link a family owner hands out: create and destroy are the owner's side,
# show and join the side of the person who received it.
class FamilyLinksController < ApplicationController
  include RequiresOwnedFamily

  skip_before_action :require_login, only: [:show, :join]
  before_action :require_owned_family, only: [:create, :destroy]
  before_action :keep_token_private, :find_family, only: [:show, :join]

  def create
    flash[:join_token] = @family.create_join_link!
    redirect_to family_path(anchor: "join-link")
  end

  def destroy
    @family.revoke_join_link!
    redirect_to family_path(anchor: "join-link"), notice: t(".notice")
  end

  # Kept in the session, so that logging in and registering lead back here
  # without the token in their own addresses.
  def show
    return if current_user

    session[:return_to] = family_join_path(params[:token])
    if @family.room_for?
      session[:join_token] = params[:token]
    else
      session.delete(:join_token)
    end
  end

  def join
    return redirect_to family_join_path(params[:token]) unless current_user

    @family.join!(current_user, token: params[:token])
    redirect_to family_path, notice: t(".notice")
  rescue ActiveRecord::RecordNotFound
    render_invalid
  rescue ActiveRecord::RecordInvalid
    # The page says what is in the way: a full family, or another one.
    render :show, status: :unprocessable_content
  end

  private

  # Not "no-referrer": browsers then send "Origin: null" along with the form,
  # and the forgery check refuses it.
  def keep_token_private
    response.headers["Referrer-Policy"] = "strict-origin"
    no_store
  end

  def find_family
    @family = Family.for_join_token(params[:token])
    render_invalid unless @family
  end

  def render_invalid
    session.delete(:join_token)
    render :invalid, status: :not_found
  end
end
