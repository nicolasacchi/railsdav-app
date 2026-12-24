import { Controller } from "@hotwired/stimulus"
import { announce } from "lib/announce"

const SHOWN = 8000
const SHOWN_WITH_BUTTON = 16000

// The message of the last action. A notice goes away by itself, but not while
// the pointer or the focus is on it; a problem stays until it is closed.
export default class extends Controller {
  static values = { shown: Number }

  connect() {
    // Screen readers skip a live region that is already filled when the page
    // loads, so the text is said through one that is not.
    const message = this.element.querySelector("[role]")
    announce(message.textContent)
    this.passing = message.role === "status"
    message.removeAttribute("role")
    this.release()
  }

  disconnect() {
    this.hold()
  }

  hold() {
    clearTimeout(this.timer)
  }

  release() {
    this.hold()
    if (!this.passing) return

    const hasButton = this.element.querySelector("form, a") !== null
    this.timer = setTimeout(() => this.close(), this.shownValue || (hasButton ? SHOWN_WITH_BUTTON : SHOWN))
  }

  close() {
    this.hold()
    this.element.classList.add("is-leaving")
    setTimeout(() => this.element.remove(), 160)
  }
}
