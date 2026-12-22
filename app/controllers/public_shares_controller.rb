class PublicSharesController < ApplicationController
  skip_before_action :require_login

  def show
    @share = AddressbookShare.find_by!(token: params[:token])
    @addressbook = @share.addressbook
    # Unauthenticated: page it, so one request cannot make the server parse a
    # whole 10k-contact book, and list people (not group cards) by name.
    scope = @addressbook.contacts.individuals.non_bootstrap.display_order.order(:id)
    @total = scope.count
    @pagy, @contacts = pagy(scope, count: @total)
    @displays = @contacts.map { |c| c.encrypted? ? nil : Vcard::Parser.parse(c.vcard_data) }
  end
end
