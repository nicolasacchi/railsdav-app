# One change to several contacts.
class BulkChangesController < ApplicationController
  # More go to a background job with a page of its own.
  AT_ONCE = 100
  EXPORT_FORMATS = %w[vcf csv json].freeze

  def create
    return export if params[:change] == "export"
    return render(plain: calls_question) if params[:change] == "count_calls"

    arguments = { change: params[:change], to: params[:to], group: params[:group].presence || params[:new_group], policy: params[:policy] }
    problem = selection_problem || Contacts::BulkChange.new(user: current_user, **arguments).problem
    return redirect_to back_path, alert: t(".problems.#{problem}"), status: :see_other if problem

    work = { user: current_user, kind: "bulk", params: arguments.merge(ids: ids), total: ids.size }
    if ids.size > AT_ONCE
      return redirect_to operation_path(ContactOperation.start!(**work)), status: :see_other
    end

    report(ContactOperation.run!(**work))
    redirect_to back_path, status: :see_other
  end

  private

  # A sentence for the question before the contacts are deleted; none without calls.
  def calls_question
    count = Contacts::CallLog.count_only_of(ids, user: current_user)
    count.positive? ? t("contact_lists.selection_bar.delete_confirm.calls", count: count, number: helpers.number_with_delimiter(count)) : ""
  end

  def selection_problem
    :nothing_chosen if ids.empty?
  end

  # Each value one number, or several with commas: a form may not have more than
  # a few thousand fields.
  def ids
    @ids ||= Array(params[:ids]).flat_map { |value| value.to_s.split(",") }.map(&:to_i).uniq
  end

  def back_path
    url_from(params[:return_to]) || all_contacts_path
  end

  def report(operation)
    changed = operation.params.dig("result", "changed").to_i
    flash[changed.positive? ? :notice : :alert] = helpers.bulk_change_report(operation).join(" ")
    flash[:undo_operation_id] = operation.id if changed.positive?
  end

  def export
    format = params[:export_format].presence_in(EXPORT_FORMATS) || "vcf"
    return redirect_to back_path, alert: t(".problems.#{selection_problem}"), status: :see_other if selection_problem

    contacts = Contact.individuals.non_bootstrap.where(id: ids, addressbook_id: readable_book_ids).display_order.order(:id)
    contacts = contacts.unencrypted unless format == "vcf"
    send_data Contacts::Exporter.public_send("to_#{format}", contacts),
              filename: "#{t(".export_filename")}.#{format}",
              type: { "vcf" => "text/vcard", "csv" => "text/csv", "json" => "application/json" }.fetch(format)
  end

  def readable_book_ids
    Contacts::Listing.new(user: current_user, params: {}).books.map(&:id)
  end
end
