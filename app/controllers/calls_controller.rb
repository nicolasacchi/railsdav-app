# Every call of the contacts in the user's own books. The callers nobody has
# decided about yet have a page of their own (AutoContactsController).
class CallsController < ApplicationController
  def index
    @outcome = params[:outcome].presence_in(Contacts::CallLog::OUTCOMES.keys)
    @q = params[:q].to_s.strip
    @pagy, calls = pagy(Contacts::CallLog.call(user: current_user, outcome: @outcome, query: @q))
    # By day, and in each day the calls of one person in a row together.
    @days = calls.to_a.group_by { |call| call.occurred_at.to_date }.transform_values do |day|
      day.chunk_while { |call, earlier| call.contact_id == earlier.contact_id }.to_a
    end
  end
end
