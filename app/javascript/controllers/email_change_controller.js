import { Controller } from "@hotwired/stimulus"

// Asks for the current password only once the email address has been changed.
export default class extends Controller {
  static targets = ["email", "password"]
  static values = { saved: String }

  connect() {
    this.update()
  }

  update() {
    const changed = this.emailTarget.value.trim().toLowerCase() !== this.savedValue.toLowerCase()
    this.passwordTarget.hidden = !changed
    this.passwordTarget.querySelector("input").required = changed
  }
}
