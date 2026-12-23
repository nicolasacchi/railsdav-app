module Api
  # Lets callscreen propagate an operator's "trust this caller" decision UP into
  # the shared address book: when the operator taps Whitelist in an ntfy push,
  # callscreen POSTs here so the central policy learns it too (durable — it
  # survives a callscreen DB reset, and a future second tenant inherits it).
  #
  # Idempotent: the number is let through from now on; an unknown number
  # creates a minimal contact in the user's default book. A new or changed card
  # is recorded as a CardDAV sync change so address-book clients pick it up.
  #
  # This is a thin "policy = allow" alias over ContactPoliciesController, kept for
  # backward compatibility with existing callscreen deployments.
  class ContactAllowsController < ContactPoliciesController
    def create
      params[:policy] = "allow"
      super
    end
  end
end
