import { Controller } from "@hotwired/stimulus"

// Shows and hides what is typed into a password field. Without this script the
// button stays hidden.
export default class extends Controller {
  static targets = ["input", "button"]

  connect() {
    const { textContent, ariaLabel, dataset } = this.buttonTarget
    this.words = { password: [textContent, ariaLabel], text: [dataset.hide, dataset.hideLabel] }
    this.buttonTarget.hidden = false
  }

  toggle() {
    this.turnInto(this.inputTarget.type === "password" ? "text" : "password")
    this.inputTarget.focus()
  }

  // Browsers offer to save only what is sent from a password field.
  hide() {
    this.turnInto("password")
  }

  turnInto(type) {
    this.inputTarget.type = type
    const [text, label] = this.words[type]
    this.buttonTarget.textContent = text
    this.buttonTarget.ariaLabel = label
  }
}
