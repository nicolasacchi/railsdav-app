import { Controller } from "@hotwired/stimulus"

// A form with one file: the file can be dropped anywhere on it, and the button
// says that it is being sent. A large import takes a minute, and a second press
// would start it again.
export default class extends Controller {
  static targets = ["input", "button"]
  static values = { busy: String }

  over(event) {
    if (!event.dataTransfer.types.includes("Files")) return

    event.preventDefault()
    this.element.classList.add("is-over")
  }

  leave(event) {
    if (!this.element.contains(event.relatedTarget)) this.element.classList.remove("is-over")
  }

  drop(event) {
    this.element.classList.remove("is-over")
    const [file] = event.dataTransfer.files
    if (!file) return

    event.preventDefault()
    const files = new DataTransfer()
    files.items.add(file)
    this.inputTarget.files = files.files
  }

  send(event) {
    if (this.label) return event.preventDefault()

    this.label = this.buttonTarget.textContent
    this.buttonTarget.textContent = this.busyValue
    this.buttonTarget.setAttribute("aria-disabled", "true")
  }

  // The browser's "back" shows the page as it was left.
  reset() {
    if (!this.label) return

    this.buttonTarget.textContent = this.label
    this.buttonTarget.removeAttribute("aria-disabled")
    this.label = null
  }
}
