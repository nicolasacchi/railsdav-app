module Api
  # Callscreen reports every finished inbound call here. The number is never
  # trusted to be known: Contacts::CallerCapture decides whether it is already
  # in the tenant's book, shared from a family member, captured as a new
  # "unknown caller", or skipped (spam, capture disabled, …). `contact_id` is
  # also set on a skip when a contact of the tenant is the reason for it.
  #
  # Idempotent per `call_id`: callscreen may report one call several times as
  # its status settles.
  class CallEventsController < BaseController
    include ResolvesApiUser
    before_action :resolve_api_user!

    STATUS_FORMAT = /\A[a-z_]{1,20}\z/
    MAX_REF_LENGTH = 100
    MAX_CLOCK_SKEW = 1.day

    def create
      e164 = SpamNumber.normalize_e164(text_param(:phone))
      return render(json: { ok: false, error: "invalid_phone" }, status: :unprocessable_content) if e164.nil?

      status = text_param(:status).to_s
      unless STATUS_FORMAT.match?(status)
        return render(json: { ok: false, error: "invalid_status" }, status: :unprocessable_content)
      end

      result = Contacts::CallerCapture.call(
        user: @api_user,
        phone: e164,
        status: status,
        ref: text_param(:call_id)&.first(MAX_REF_LENGTH).presence,
        summary: text_param(:summary),
        declared_name: text_param(:caller_name),
        declared_organization: text_param(:caller_organization),
        occurred_at: occurred_at,
        call_url: text_param(:call_url)
      )

      render json: {
        ok: true,
        action: result.action.to_s,
        contact_id: (result.contact || result.auto_contact&.contact)&.id,
        reason: result.reason
      }
    end

    # The owner deleted a call in callscreen. The reference alone identifies it:
    # `phone` may come along, but the contacts that list the call may have
    # changed their numbers since.
    def destroy
      ref = text_param(:call_id)&.first(MAX_REF_LENGTH).presence
      return render(json: { ok: false, error: "missing_call_id" }, status: :unprocessable_content) if ref.nil?

      contact_ids = Contacts::CallEraser.call(user: @api_user, ref: ref)
      render json: {
        ok: true,
        action: contact_ids.any? ? "removed" : "skipped",
        contact_id: contact_ids.first,
        reason: ("not_found" if contact_ids.empty?)
      }
    end

    private

    # Arrays and hashes are rejected rather than stringified: `["+39…"].to_s`
    # still parses as a valid phone number.
    def text_param(key)
      value = params[key]
      value.to_s if value.is_a?(String) || value.is_a?(Numeric)
    end

    # A timestamp from the future would pin the caller to the top of the
    # "recent" list indefinitely, so anything past the allowed skew is now.
    def occurred_at
      now = Time.current
      at = Time.iso8601(text_param(:occurred_at).to_s).in_time_zone
      at > now + MAX_CLOCK_SKEW ? now : at
    rescue ArgumentError
      now
    end
  end
end
