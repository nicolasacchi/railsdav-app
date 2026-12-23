import { Controller } from "@hotwired/stimulus"

// The phone's own "Share" where there is one; else what is there anyway.
export default class extends Controller {
  static targets = ["button", "fallback"]
  static values = { text: String, url: String }

  connect() {
    if (!navigator.share) return

    this.buttonTarget.hidden = false
    this.fallbackTargets.forEach((element) => { element.hidden = true })
  }

  async share() {
    try {
      await navigator.share({ text: this.textValue, url: this.urlValue })
    } catch (error) {
      // Closed without choosing anybody.
      if (error.name !== "AbortError") throw error
    }
  }
}
