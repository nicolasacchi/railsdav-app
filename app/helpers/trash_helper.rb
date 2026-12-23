module TrashHelper
  # "ancora 12 giorni": the job that deletes for good runs once a day.
  def trash_time_left(time)
    days = ((time + ContactVersion::KEPT_FOR - Time.current) / 1.day).ceil
    days < 1 ? t("trash.last_day") : t("trash.days_left", count: days)
  end

  # A number or an address that tells people of the same name apart.
  def trash_hint(version)
    hint = version_hint(version)
    hint&.include?("@") ? hint : phone_text(hint) if hint
  end
end
