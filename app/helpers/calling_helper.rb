module CallingHelper
  # What a contact can be set to, in the order it is offered.
  CHOICES = %w[allow screen voicemail block inherit].freeze

  def call_choice_options(selected)
    options_for_select(CHOICES.map { |choice| [t("calling.policies.#{choice}"), choice] }, selected)
  end

  # Callscreen may report a status this version has no name for.
  def call_status_label(status)
    t("calling.call_statuses.#{status}", default: status.humanize)
  end
end
