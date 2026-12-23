import { Controller } from "@hotwired/stimulus"

// Opens and closes a <dialog class="sheet">. The element with the controller
// holds both the button and the dialog.
export default class extends Controller {
  static targets = ["dialog"]

  open() {
    this.dialogTarget.showModal()
  }

  close() {
    this.dialogTarget.close()
  }

  // A click on the dialog itself, not on what is in it, is one beside the sheet.
  backdrop(event) {
    if (event.target === this.dialogTarget) this.close()
  }
}
