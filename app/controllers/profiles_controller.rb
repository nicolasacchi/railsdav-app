class ProfilesController < ApplicationController
  skip_before_action :require_email

  SECTIONS = %w[account password callers].freeze

  # A session somebody else got hold of must not serve to guess the password.
  rate_limit to: 10, within: 1.hour, only: [:update, :destroy], by: -> { current_user.id },
             if: -> { params[:current_password].present? || params[:password].present? },
             with: -> { redirect_to edit_profile_path, alert: t("profiles.too_many_passwords") }

  before_action :set_user

  # The address of a change that was refused, opened again by a step back.
  def show
    flash.keep
    redirect_to edit_profile_path
  end

  def edit
  end

  def update
    incomplete = @user.email.blank?
    @user.assign_attributes(profile_params)
    @user.password_challenge = params[:current_password].to_s if needs_current_password?
    # Which form shows what went wrong, and where the page opens afterwards.
    @section = params[:section].presence_in(SECTIONS) || "account"
    return render :edit, status: :unprocessable_content unless @user.save

    old_address = @user.email_before_last_save if @user.saved_change_to_email?
    AccountMailer.email_changed(@user, old_address: old_address, by: @user).deliver_later if old_address.present?

    if @user.saved_change_to_password_digest?
      # The present session was opened with the old password and is over.
      start_session_for(@user)
      return redirect_to edit_profile_path, notice: t(".password_changed")
    end

    refresh_locale
    # Nobody without an address gets any further than this page.
    redirect_to incomplete ? all_contacts_path : edit_profile_path(anchor: params[:section].presence_in(SECTIONS)), notice: t(".updated")
  end

  def destroy
    if @user.authenticate(params[:password].to_s)
      @user.destroy!
      end_session
      redirect_to login_path, notice: t(".deleted")
    else
      @refused = true
      render :edit, status: :unprocessable_content
    end
  end

  private

  def set_user
    @user = current_user
  end

  # Password resets go to the email address, so changing it is as good as
  # changing the password: a borrowed session alone must not be enough.
  def needs_current_password?
    @user.password_digest_changed? || (@user.email_was.present? && @user.email_changed?)
  end

  def profile_params
    params.require(:user).permit(:email, :password, :locale, :auto_capture_callers, :auto_contacts_addressbook_id, :online_enrichment)
  end
end
