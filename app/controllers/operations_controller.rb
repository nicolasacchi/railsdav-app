# What the user did to many contacts: all of it, and a page for each one that says
# how far it is, what came out and offers to undo it.
class OperationsController < ApplicationController
  # A frame that follows the operation asks for this page again and again.
  layout -> { turbo_frame_request? ? "turbo_rails/frame" : "application" }

  PER_PAGE = 25

  before_action :set_operation, except: :index

  def index
    @pagy, operations = pagy(ContactOperation.where(user: current_user).listed, limit: PER_PAGE)
    @operations = operations.to_a
  end

  def show
  end

  # From a message ("Annulla") the user goes on where they were, unless there is
  # work left to follow.
  def undo
    return redirect_to operation_path(@operation), alert: helpers.operation_undo_refusal(@operation) unless @operation.anything_to_undo?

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
