import { Controller } from "@hotwired/stimulus"

// Reloads the turbo-frame around it until the server answers without this
// element. The interval goes on after a failed request.
export default class extends Controller {
  static values = { url: String, every: { type: Number, default: 2000 } }

  connect() {
    this.timer = setInterval(() => this.reload(), this.everyValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  reload() {
    const frame = this.element.closest("turbo-frame")
    if (!frame || frame.hasAttribute("busy") || document.hidden) return

    if (frame.src) {
      frame.reload()
    } else {
      frame.src = this.urlValue
    }
  }
}
