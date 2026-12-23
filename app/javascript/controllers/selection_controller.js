import { Controller } from "@hotwired/stimulus"

const LONG_PRESS = 450
const MOVED = 10
// The page about merging wants one field per contact and takes few; a form with
// thousands of fields is refused.
const MOST_FIELDS = 100
const MERGE = { least: 2, most: 10 }

function inWords(text, count) {
  return text.replace("{n}", new Intl.NumberFormat(document.documentElement.lang, { useGrouping: "always" }).format(count))
}

// Choosing several contacts of the list, or all that match its filters, and the
// bar with what can be done to them. Rows come and go, so what is chosen is kept
// here and not only in the boxes.
export default class extends Controller {
  static targets = ["bar", "count", "all", "merge", "delete", "toggle"]

  connect() {
    this.reset()
  }

  reset() {
    this.chosen = new Set()
    // All that match the filters, except these.
    this.everything = false
    this.except = new Set()
    this.last = null
  }

  get size() {
    return this.everything ? this.total - this.except.size : this.chosen.size
  }

  get total() {
    return Number(this.element.querySelector("[data-total]")?.dataset.total || 0)
  }

  // With a single page every contact has its box and can be named.
  get byFilter() {
    return this.everything && this.element.querySelectorAll(".contact-block").length > 1
  }

  get boxes() {
    return [...this.element.querySelectorAll('input[name="ids[]"]')]
  }

  // ---------- Choosing ----------

  change({ target }) {
    if (target.name !== "ids[]") return

    this.set(target, target.checked)
    if (this.shift && this.last?.isConnected) this.chooseUpTo(this.last, target)
    this.last = target
    this.show()
  }

  set(box, chosen) {
    box.checked = chosen
    if (this.everything) this.except[chosen ? "delete" : "add"](box.value)
    else this.chosen[chosen ? "add" : "delete"](box.value)
  }

  async chooseUpTo(from, to) {
    const list = this.application.getControllerForElementAndIdentifier(this.element, "contact-list")
    await list.fillBetween(from.closest(".contact-block"), to.closest(".contact-block"))

    const boxes = this.boxes
    const [first, last] = [boxes.indexOf(from), boxes.indexOf(to)].sort((a, b) => a - b)
    boxes.slice(first, last + 1).forEach((box) => this.set(box, to.checked))
    this.show()
  }

  selectAll() {
    this.reset()
    this.everything = true
    this.mark()
    this.show()
  }

  clear(event) {
    if (event?.defaultPrevented || document.querySelector("dialog[open], :popover-open")) return

    this.reset()
    this.element.classList.remove("is-selecting")
    this.mark()
    this.show()
  }

  toggleMode() {
    if (this.element.classList.contains("is-selecting")) return this.clear()

    this.element.classList.add("is-selecting")
    this.show()
  }

  // The boxes of new rows.
  mark() {
    for (const box of this.boxes) {
      box.checked = this.everything ? !this.except.has(box.value) : this.chosen.has(box.value)
    }
  }

  loaded({ detail: { keep } }) {
    if (keep) this.mark()
    else this.clear()
    this.show()
  }

  // ---------- Fingers: a long press starts choosing, then a tap is enough ----------

  press(event) {
    if (event.pointerType !== "touch") return

    const row = event.target.closest(".contact-row")
    this.pressed = false
    this.start = { x: event.clientX, y: event.clientY }
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.longPress(row), LONG_PRESS)
  }

  moved(event) {
    if (!this.start) return
    if (Math.hypot(event.clientX - this.start.x, event.clientY - this.start.y) > MOVED) this.release()
  }

  release() {
    clearTimeout(this.timer)
    this.start = null
  }

  longPress(row) {
    this.pressed = true
    this.start = null
    this.element.classList.add("is-selecting")
    this.toggleRow(row)
  }

  // The browser's own menu for a link comes with the same long press.
  menu(event) {
    if (this.start || this.pressed) event.preventDefault()
  }

  // Before the link of the row gets the click.
  tap(event) {
    this.shift = event.shiftKey
    if (this.pressed) {
      // The end of the long press.
      this.pressed = false
      event.preventDefault()
      event.stopPropagation()
      return
    }
    if (!this.element.classList.contains("is-selecting") || event.target.closest(".contact-row__check")) return

    const row = event.target.closest(".contact-row")
    if (!row) return
    event.preventDefault()
    event.stopPropagation()
    this.toggleRow(row)
  }

  toggleRow(row) {
    const box = row?.querySelector('input[name="ids[]"]')
    if (!box) return

    this.set(box, !box.checked)
    this.last = box
    this.show()
  }

  // ---------- The bar ----------

  show() {
    const { size, total } = this
    const choosing = this.element.classList.contains("is-selecting")
    this.barTarget.hidden = size === 0 && !choosing
    this.element.classList.toggle("has-selection", size > 0)
    this.toggleTarget.setAttribute("aria-pressed", choosing)

    this.countTarget.textContent = inWords(size === 1 ? this.countTarget.dataset.one : this.countTarget.dataset.other, size)
    this.allTarget.hidden = size === total
    this.allTarget.textContent = inWords(this.allTarget.dataset.text, total)
    if (this.hasMergeTarget) {
      this.mergeTarget.disabled = size < MERGE.least || size > MERGE.most || this.byFilter
      this.mergeTarget.dataset.turboConfirm = inWords(this.mergeTarget.dataset.text, size)
    }
    if (this.hasDeleteTarget) {
      const { one, other } = this.deleteTarget.dataset
      this.deleteTarget.dataset.turboConfirm = inWords(size === 1 ? one : other, size)
    }
    for (const button of this.barTarget.querySelectorAll(".selection-bar__actions .btn:not([data-selection-target=merge])")) button.disabled = size === 0
  }

  // What is sent: the chosen contacts, or "all" beside the filters the form has.
  fill({ target, formData }) {
    if (target !== this.barTarget) return

    formData.delete("ids[]")
    if (this.byFilter) {
      formData.set("all", "1")
      formData.set("except", [...this.except].join(","))
      return
    }

    const ids = this.everything ? this.boxes.filter((box) => box.checked).map((box) => box.value) : [...this.chosen]
    if (ids.length > MOST_FIELDS) formData.set("ids[]", ids.join(","))
    else ids.forEach((id) => formData.append("ids[]", id))
  }
}
