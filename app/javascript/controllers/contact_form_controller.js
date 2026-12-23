import { Controller } from "@hotwired/stimulus"

// The form of a contact: asks before what was typed is lost, and says when a
// number is saved already.
export default class extends Controller {
  static targets = ["phones", "saved", "problem"]
  static values = { changed: Boolean, checkUrl: String, except: Number, question: String, leave: String }

  connect() {
    // Before the list, which opens another contact in the place of the form.
    addEventListener("click", this.leaving, { capture: true })
    addEventListener("beforeunload", this.closing)
    this.element.addEventListener("input", this.change)
    this.element.addEventListener("change", this.change)
    this.element.addEventListener("submit", this.sent)
    this.element.addEventListener("turbo:submit-end", this.answered)
    if (this.hasProblemTarget) this.problemTarget.focus()
  }

  disconnect() {
    removeEventListener("click", this.leaving, { capture: true })
    removeEventListener("beforeunload", this.closing)
  }

  change = () => { this.changedValue = true }
  sent = () => { this.changedValue = false }

  // Without an answer nothing is saved and the form is still here.
  answered = ({ detail: { error, fetchResponse } }) => {
    if (error || fetchResponse?.statusCode >= 500) this.changedValue = true
  }

  // The browser asks in its own words, whatever is said here.
  closing = (event) => {
    if (this.changedValue) event.preventDefault()
  }

  leaving = async (event) => {
    const link = event.target.closest("a[href]")
    if (!this.changedValue || !link || link.target || event.button || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return

    event.preventDefault()
    event.stopImmediatePropagation()
    if (await this.mayLeave()) link.click()
  }

  // Also asked by the list, for a step back in the browser. The dialog of the
  // site (lib/confirm) takes its words from a button.
  async mayLeave() {
    const button = document.createElement("button")
    button.className = "btn--danger"
    button.textContent = this.leaveValue
    if (!await window.Turbo.config.forms.confirm(this.questionValue, this.element, button)) return false

    this.changedValue = false
    return true
  }

  async check() {
    const query = new URLSearchParams(new URL(this.checkUrlValue, location.origin).search)
    if (this.exceptValue) query.set("except", this.exceptValue)
    query.append("check[]", "")
    for (const input of this.phonesTarget.querySelectorAll("input")) {
      if (input.value.trim()) query.append("check[]", input.value)
    }

    this.request?.abort()
    this.request = new AbortController()
    try {
      const response = await fetch(`${this.checkUrlValue.split("?")[0]}?${query}`, { signal: this.request.signal })
      if (response.ok && !response.redirected) this.savedTarget.innerHTML = await response.text()
    } catch {
      // Only a hint: without it the form is as good as before.
    }
  }
}
