import { Controller } from "@hotwired/stimulus"

const PAUSE = 150

// Searches while the user types: says which address has the answer, whoever
// shows the list loads it (contact_list_controller.js). Without this script the
// form is sent as usual.
export default class extends Controller {
  type() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.search(), PAUSE)
  }

  submit(event) {
    event.preventDefault()
    this.search()
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  search() {
    clearTimeout(this.timer)
    const fields = [...new FormData(this.element)].filter(([, value]) => value.trim())
    const query = new URLSearchParams(fields).toString()
    const url = new URL(this.element.action).pathname + (query && `?${query}`)
    this.dispatch("search", { detail: { url } })
  }
}
