# The page of one change to many contacts: how far it is, what came out, undo.
class OperationsController < ApplicationController
  # A frame that follows the operation asks for this page again and again.
  layout -> { turbo_frame_request? ? "turbo_rails/frame" : "application" }

  before_action :set_operation

  def show
  end

  # From a message ("Annulla") the user goes on where they were, unless there is
  # work left to follow.
  def undo
    return redirect_to operation_path(@operation), alert: t(".too_late") unless @operation.undoable?

    @operation.undo!
    back = url_from(params[:return_to])
    return redirect_to operation_path(@operation) if back.nil? || @operation.in_progress?

    redirect_to back, notice: helpers.operation_undo_report(@operation).join(" ")
  end

  private

  def set_operation
    @operation = ContactOperation.where(user: current_user).find(params[:id])
  end
end
