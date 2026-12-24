import { Controller } from "@hotwired/stimulus"

// For a sheet that holds a form: what was typed and not sent is gone once the
// sheet is closed.
export default class extends Controller {
  reset({ newState }) {
    if (newState === "closed") this.element.querySelectorAll("form").forEach((form) => form.reset())
  }
}
