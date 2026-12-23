# Sets @family to the family the signed-in user owns, or turns them away.
module RequiresOwnedFamily
  extend ActiveSupport::Concern

  private

  def require_owned_family
    @family = current_user.family
    return if @family&.owned_by?(current_user)

    redirect_to family_path, alert: t("families.owner_only")
  end
end
