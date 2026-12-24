import { Controller } from "@hotwired/stimulus"

// Asks before a user name is saved that is another one: phones sign in with it.
// lib/confirm shows the question once the event gets to the window.
export default class extends Controller {
  static targets = ["name"]
  static values = { saved: String, question: String }

  ask() {
    if (this.nameTarget.value.trim() === this.savedValue) delete this.element.dataset.turboConfirm
    else this.element.dataset.turboConfirm = this.questionValue
  }
}
