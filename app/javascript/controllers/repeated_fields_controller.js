import { Controller } from "@hotwired/stimulus"

// Rows of one kind in a form (numbers, addresses): adds one, takes one away.
// The page ends with an empty row, which is all there is without JavaScript.
export default class extends Controller {
  static targets = ["row", "add", "remove"]

  connect() {
    if (!this.blank) {
      const last = this.rowTargets.at(-1)
      this.blank = last.cloneNode(true)
      if (this.rowTargets.length > 1 && !this.filled(last)) last.remove()
    }
    this.addTarget.hidden = false
  }

  removeTargetConnected(button) {
    button.hidden = false
  }

  add() {
    const last = this.rowTargets.at(-1)
    const row = this.blank.cloneNode(true)
    this.empty(row)
    this.number(row, this.rowTargets.length + 1)
    row.hidden = false
    last.after(row)
    this.inputs(row).at(0).focus()
  }

  // The row is sent empty instead of not at all: the server tells by their
  // place which line of the card the other rows belong to.
  remove(event) {
    const row = this.rowTargets.find(row => row.contains(event.currentTarget))
    this.empty(row)
    row.hidden = true
    this.addTarget.focus()
    row.dispatchEvent(new Event("change", { bubbles: true }))
  }

  inputs(row) {
    return [...row.querySelectorAll("input")]
  }

  filled(row) {
    return this.inputs(row).some(input => input.value.trim() !== "")
  }

  empty(row) {
    this.inputs(row).forEach(input => { input.value = "" })
  }

  number(row, number) {
    for (const element of row.querySelectorAll("[id], [for], [aria-label]")) {
      for (const name of ["id", "for", "aria-label"]) {
        const text = element.getAttribute(name)
        if (text) element.setAttribute(name, text.replace(/\d+/, number))
      }
    }
    const legend = row.querySelector("legend")
    if (legend) legend.textContent = legend.textContent.replace(/\d+/, number)
  }
}
