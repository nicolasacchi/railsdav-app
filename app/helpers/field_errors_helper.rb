module FieldErrorsHelper
  # What is wrong with one field, as a sentence to stand right below it.
  def field_error_text(record, attribute)
    record.errors.full_messages_for(attribute).first
  end

  def field_error(record, attribute, id:)
    text = field_error_text(record, attribute)
    tag.span(text, class: "field__error", id: id, role: "alert") if text
  end
end
