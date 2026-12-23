import { Controller } from "@hotwired/stimulus"

// A list of boxes to tick, a box for all of them, and a bar that says how many
// are chosen. With +ids+ (commas between them) "all" reaches beyond the page.
// Without this script the bar is simply there.
export default class extends Controller {
  static targets = ["box", "all", "bar", "label"]
  static values = { ids: String, one: String, other: String }

  connect() {
    this.everything = false
    this.allTarget.hidden = false
    this.show()
  }

  get unticked() {
    return this.boxTargets.filter((box) => !box.checked)
  }

  get size() {
    const boxes = this.boxTargets.length
    const total = this.everything && this.idsValue ? this.idsValue.split(",").length : boxes
    return total - this.unticked.length
  }

  change({ target }) {
    if (this.allTarget.contains(target)) {
      this.everything = target.checked
      this.boxTargets.forEach((box) => { box.checked = target.checked })
    }
    this.show()
  }

  clear() {
    this.everything = false
    this.boxTargets.forEach((box) => { box.checked = false })
    this.show()
    this.allBox.focus()
  }

  get allBox() {
    return this.allTarget.querySelector("input")
  }

  show() {
    const { size } = this
    this.allBox.checked = size > 0 && this.unticked.length === 0
    this.allBox.indeterminate = size > 0 && this.unticked.length > 0
    this.barTarget.hidden = size === 0
    if (size === 0) this.everything = false

    const words = (one, other) => (size === 1 ? one : other.replace("{n}", new Intl.NumberFormat(document.documentElement.lang, { useGrouping: "always" }).format(size)))
    this.labelTarget.textContent = words(this.labelTarget.dataset.one, this.labelTarget.dataset.other)
    if (this.hasOtherValue) this.element.dataset.turboConfirm = words(this.oneValue, this.otherValue)
  }

  // One field for all: a form with thousands of fields is refused.
  fill({ formData }) {
    if (!this.everything || !this.idsValue) return

    const left = new Set(this.unticked.map((box) => box.value))
    formData.set("ids[]", this.idsValue.split(",").filter((id) => !left.has(id)).join(","))
  }
}
