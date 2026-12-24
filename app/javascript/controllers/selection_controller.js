import { Controller } from "@hotwired/stimulus"
import { sayNoAnswer } from "lib/flash"

const LONG_PRESS = 450
const MOVED = 10
// A form with thousands of fields is refused.
const MOST_FIELDS = 100
const COUNTED_WITHIN = 3000
const MERGE = { least: 2, most: 10 }

function inWords(text, count) {
  return text.replace("{n}", new Intl.NumberFormat(document.documentElement.lang, { useGrouping: "always" }).format(count))
}

// Choosing several contacts of the list, or all that are in it, and the bar with
// what can be done to them. Rows come and go while the user scrolls, searches and
// filters, so what is chosen is kept here and not only in the boxes.
export default class extends Controller {
  static targets = ["bar", "count", "all", "merge", "delete", "toggle", "groupChoice", "removeGroup", "bookChoice", "move", "copy", "change", "left"]

  connect() {
    this.reset()
    // From an empty group, whose people are to be chosen here.
    if (location.hash === "#select" && this.boxes.length) {
      history.replaceState(history.state, "", location.pathname + location.search)
      this.toggleMode()
    }
  }

  disconnect() {
    this.request?.abort()
  }

  reset() {
    this.request?.abort()
    // The ids, each with the books and groups its box names.
    this.chosen = new Map()
    // The ids in the list as it is now; null while all that are chosen are in it.
    this.listed = null
    this.last = null
  }

  get size() {
    return this.chosen.size
  }

  // Those that a search or a filter has taken out of the list.
  outOfSight(ids = [...this.chosen.keys()]) {
    return this.listed ? ids.filter((id) => !this.listed.has(id)).length : 0
  }

  // The chosen ones a change can reach. +kind+: "writable" or "own", for what only
  // the owner of a book decides.
  within(kind) {
    const books = new Set(this.barTarget.dataset[kind].split(" "))
    return [...this.chosen].filter(([, places]) => books.has(places.books)).map(([id]) => id)
  }

  get total() {
    return Number(this.element.querySelector("[data-total]")?.dataset.total || 0)
  }

  get boxes() {
    return [...this.element.querySelectorAll('input[name="ids[]"]')]
  }

  get list() {
    return this.application.getControllerForElementAndIdentifier(this.element, "contact-list")
  }

  // Everybody in the list, also where the browser has no rows: [[id, places], …].
  async everybody() {
    if (this.element.querySelectorAll(".contact-block").length <= 1) return this.boxes.map((box) => [box.value, box.dataset])

    this.request?.abort()
    const { signal } = this.request = new AbortController()
    const url = new URL(this.list.listUrl, location.origin)
    url.searchParams.set("places", 1)
    const people = JSON.parse(await this.list.read(this.list.rowsUrlValue + url.search, signal))
    return people.map(([id, book, groups]) => [String(id), { books: String(book), groups: groups.join(" ") }])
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
    if (chosen) this.chosen.set(box.value, box.dataset)
    else this.chosen.delete(box.value)
  }

  async chooseUpTo(from, to) {
    await this.list.fillBetween(from.closest(".contact-block"), to.closest(".contact-block"))

    const boxes = this.boxes
    const [first, last] = [boxes.indexOf(from), boxes.indexOf(to)].sort((a, b) => a - b)
    boxes.slice(first, last + 1).forEach((box) => this.set(box, to.checked))
    this.show()
  }

  // Beside those that were chosen before.
  async selectAll() {
    try {
      const everybody = await this.everybody()
      everybody.forEach(([id, places]) => this.chosen.set(id, places))
      this.mark()
      this.show()
    } catch {
      if (!this.request.signal.aborted) sayNoAnswer()
    }
  }

  clear(event) {
    if (event?.defaultPrevented || document.querySelector("dialog[open], :popover-open")) return
    // There Escape empties the field.
    if (event?.target === this.list?.queryTarget) return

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
      box.checked = this.chosen.has(box.value)
      if (box.checked) this.chosen.set(box.value, box.dataset)
    }
  }

  // Another search or filter, or the same list again after a change: who was chosen
  // stays chosen.
  async loaded() {
    this.last = null
    this.listed = null
    this.mark()
    this.show()
    if (!this.size) return

    try {
      this.listed = new Set((await this.everybody()).map(([id]) => id))
      this.show()
    } catch {
      // The number is right without it.
    }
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
    this.start = null
    // Nothing to choose in a book the user may only look at.
    if (!this.boxes.length) return

    this.pressed = true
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
    const outOfSight = this.outOfSight()
    const choosing = this.element.classList.contains("is-selecting")
    this.barTarget.hidden = size === 0 && !choosing
    this.element.classList.toggle("has-selection", size > 0)
    this.toggleTarget.setAttribute("aria-pressed", choosing)
    this.toggleTarget.hidden = !this.boxes.length

    const { one, other, away } = this.countTarget.dataset
    this.countTarget.textContent = inWords(size === 1 ? one : other, size) + (outOfSight ? `, ${inWords(away, outOfSight)}` : "")
    this.allTarget.hidden = total < 2 || size - outOfSight >= total
    this.allTarget.textContent = inWords(this.allTarget.dataset.text, total)
    if (this.hasMergeTarget) this.mergeTarget.disabled = size < MERGE.least || size > MERGE.most
    if (this.hasDeleteTarget) this.deleteTarget.dataset.turboConfirm = this.deleteQuestion()
    for (const button of this.barTarget.querySelectorAll(".selection-bar__actions .btn:not([data-selection-target~=merge])")) button.disabled = size === 0
    this.offer()
  }

  deleteQuestion() {
    const words = this.deleteTarget.dataset
    const ids = this.within("writable")
    const sentence = (name, count) => inWords(words[count === 1 ? `${name}One` : `${name}Other`], count)
    const question = [inWords(ids.length === 1 ? words.one : words.other, ids.length)]
    if (this.outOfSight(ids)) question.push(sentence("away", this.outOfSight(ids)))
    if (ids.length < this.size) question.push(sentence("left", this.size - ids.length))
    return question.join(" ")
  }

  // The calls of the contacts go too. How many the server says, before the question
  // is asked; without an answer it is asked all the same.
  async countCalls(event) {
    if (!this.within("own").length) return

    event.preventDefault()
    if (this.counting) return

    this.counting = true
    let calls = ""
    try {
      const body = new FormData(this.barTarget)
      body.set("change", "count_calls")
      const response = await fetch(this.barTarget.action, { method: "POST", body, signal: AbortSignal.timeout(COUNTED_WITHIN) })
      if (response.ok && !response.redirected) calls = await response.text()
    } catch {
      // Not worth keeping anybody from deleting.
    }
    this.counting = false
    if (!this.size) return

    this.deleteTarget.dataset.turboConfirm = `${this.deleteQuestion()} ${calls}`.trim()
    this.barTarget.requestSubmit(this.deleteTarget)
  }

  // Nothing that would leave all of the chosen alone; only groups that hold one of
  // them, and books that not all of them are in.
  offer() {
    const reach = { writable: this.within("writable").length, own: this.within("own").length }
    for (const element of this.changeTargets) element.hidden = this.size > 0 && !reach[element.dataset.kind]
    for (const note of this.leftTargets) {
      const { kind, one, other } = note.dataset
      const count = this.size - reach[kind]
      note.hidden = !count
      note.textContent = inWords(count === 1 ? one : other, count)
    }
    const groups = this.held("groups")
    for (const button of this.groupChoiceTargets) button.hidden = !button.dataset.groups.split(" ").some((id) => groups.has(id))
    if (this.hasRemoveGroupTarget) this.removeGroupTarget.hidden = !reach.writable || this.groupChoiceTargets.every((button) => button.hidden)

    const books = this.held("books")
    for (const button of this.bookChoiceTargets) button.hidden = books.size === 1 && books.has(button.dataset.book)
    const elsewhere = this.bookChoiceTargets.some((button) => !button.hidden)
    if (this.hasMoveTarget) this.moveTarget.disabled ||= !elsewhere
    if (this.hasCopyTarget) this.copyTarget.hidden = !elsewhere
  }

  // The ids of the books or groups of what is chosen.
  held(kind) {
    return new Set([...this.chosen.values()].flatMap((places) => places[kind].split(" ")).filter(Boolean))
  }

  // To the page that compares the cards. The way back is the list as it is now.
  merge({ currentTarget }) {
    this.list.returning = true
    const query = new URLSearchParams({ ids: [...this.chosen.keys()].join(","), return_to: this.list.listUrl })
    location.assign(`${currentTarget.dataset.url}?${query}`)
  }

  // What is sent: all that are chosen, also those without a row.
  fill({ target, formData }) {
    if (target !== this.barTarget) return

    const ids = [...this.chosen.keys()]
    formData.delete("ids[]")
    if (ids.length > MOST_FIELDS) formData.set("ids[]", ids.join(","))
    else ids.forEach((id) => formData.append("ids[]", id))
  }
}
