import { Controller } from "@hotwired/stimulus"
import { readDraft, keepDraft, dropDraft } from "lib/drafts"

const PAUSE = 300
// The answer about a number is worth waiting for, but not for long.
const PATIENCE = 3000
// Longer than any text somebody types: a large photo, or a card with one in it.
const LONGEST = 300_000
const NOT_KEPT = ["file", "submit", "button"]
// The picture, and which version of the contact the form was opened on.
const KEPT_HIDDEN = ["photo_data", "card_etag", "shown_call_choice", "shown_group_ids"]

// The form of a contact: asks before what was typed is lost and keeps a draft of it
// where nobody can be asked, and says when a number is saved already.
export default class extends Controller {
  static targets = ["phones", "saved", "problem", "draft"]
  static values = {
    changed: Boolean, checkUrl: String, except: Number, user: Number,
    question: String, leave: String, stay: String, saveAnyway: String
  }

  connect() {
    // Before the list, which opens another contact in the place of the form.
    addEventListener("click", this.leaving, { capture: true })
    addEventListener("beforeunload", this.closing)
    addEventListener("pagehide", this.keepNow)
    addEventListener("pageshow", this.shownAgain)
    this.element.addEventListener("input", this.change)
    this.element.addEventListener("change", this.change)
    this.element.addEventListener("submit", this.sent)
    this.element.addEventListener("turbo:submit-end", this.answered)
    if (this.hasProblemTarget) this.problemTarget.focus()

    this.savedNumbers = this.checkedNumbers = this.numbers.join()
    this.untouched = this.content
    // Refused by the server: what was sent is in the fields again.
    if (this.changedValue) this.keep()
    else this.offerDraft()
  }

  disconnect() {
    this.keepNow()
    clearTimeout(this.checkTimer)
    removeEventListener("click", this.leaving, { capture: true })
    removeEventListener("beforeunload", this.closing)
    removeEventListener("pagehide", this.keepNow)
    removeEventListener("pageshow", this.shownAgain)
  }

  change = () => {
    this.changedValue = true
    clearTimeout(this.timer)
    this.timer = setTimeout(this.keepNow, PAUSE)
  }

  // Sent once it is clear that nobody else has the number, or that it does not matter.
  sent = async (event) => {
    if (!this.sure && this.numbers.join() !== this.savedNumbers && !(this.answerIsHere && !this.alreadySaved)) {
      event.preventDefault()
      event.stopImmediatePropagation()
      if (this.asking) return

      this.asking = true
      if (!this.answerIsHere) await this.check()
      const go = !this.alreadySaved || await this.ask(`${this.alreadySaved} ${this.saveAnywayValue}`, event.submitter)
      this.asking = false
      if (!go || !this.element.isConnected) return

      this.sure = true
      this.element.requestSubmit(event.submitter)
      this.sure = false
      return
    }

    if (this.changedValue) this.keep({ sent: true })
    this.changedValue = false
  }

  // Without an answer nothing is saved and the form is still here.
  answered = ({ detail: { success, error, fetchResponse } }) => {
    if (success) {
      dropDraft(this.name)
    } else if (error || fetchResponse?.statusCode >= 500) {
      this.changedValue = true
      this.keep()
    }
  }

  // "Back" from the page that refused it: nothing of this is saved.
  shownAgain = ({ persisted }) => {
    if (persisted && readDraft(this.name)) this.changedValue = true
  }

  // The browser asks in its own words, whatever is said here.
  closing = (event) => {
    if (this.changedValue) event.preventDefault()
  }

  leaving = async (event) => {
    const link = event.target.closest("a[href]")
    if (!this.changedValue || !link || link.target || event.button || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return

    event.preventDefault()
    event.stopImmediatePropagation()
    if (await this.mayLeave()) link.click()
  }

  // Also asked by the list, for a step back in the browser. The dialog of the
  // site (lib/confirm) takes its words from a button.
  async mayLeave() {
    const button = document.createElement("button")
    button.className = "btn--danger"
    button.textContent = this.leaveValue
    button.dataset.confirmStay = this.stayValue
    if (!await this.ask(this.questionValue, button)) return false

    this.changedValue = false
    this.forget()
    return true
  }

  ask(question, button) {
    return window.Turbo.config.forms.confirm(question, this.element, button)
  }

  // ---------- The draft ----------

  // The same for a new contact and for the page that says what was wrong with it.
  get name() {
    return `${this.userValue} ${this.element.getAttribute("action")}`
  }

  get fields() {
    return [...this.element.elements].filter(({ name, type }) => {
      return name && !NOT_KEPT.includes(type) && (type !== "hidden" || KEPT_HIDDEN.includes(name))
    })
  }

  get rowLists() {
    return [...this.element.querySelectorAll("[data-controller~=repeated-fields]")].map((list) => {
      return { add: list.querySelector("[data-repeated-fields-target=add]"), rows: () => [...list.querySelectorAll("[data-repeated-fields-target=row]")] }
    })
  }

  get content() {
    const values = {}
    const ticked = {}
    for (const field of this.fields) {
      const { name, type, value } = field
      if (type === "checkbox") {
        ticked[`${name} ${value}`] = field.checked
      } else {
        // null: leave alone what the form has there.
        const own = value.length > LONGEST || (name === "raw_vcard" && value === field.defaultValue && !this.hasProblemTarget)
        ;(values[name] ||= []).push(own ? null : value)
      }
    }
    return {
      values, ticked,
      hiddenRows: this.rowLists.map((list) => this.neededRows(list.rows()).map((row) => row.hidden)),
      open: [...this.element.querySelectorAll("details")].map((details) => details.open)
    }
  }

  // Without the empty ones at the end: the form has one of its own.
  neededRows(rows) {
    const last = rows.findLastIndex((row) => row.hidden || [...row.querySelectorAll("input")].some((input) => input.value.trim()))
    return rows.slice(0, last + 1)
  }

  // Compares what was entered, not empty rows.
  same(one, other) {
    const [first, second] = [one, other].map(({ values, ticked }) => {
      return JSON.stringify([Object.entries(values).map(([name, list]) => [name, list.filter(Boolean)]), ticked])
    })
    return first === second
  }

  keep(more = {}) {
    clearTimeout(this.timer)
    this.timer = null
    const { content } = this
    if (!this.hasProblemTarget && this.same(content, this.untouched)) dropDraft(this.name)
    else keepDraft(this.name, { ...content, ...more })
  }

  keepNow = () => {
    if (this.timer) this.keep()
  }

  forget() {
    clearTimeout(this.timer)
    this.timer = null
    dropDraft(this.name)
  }

  offerDraft() {
    this.draft = readDraft(this.name)
    if (!this.draft) return

    if (!this.same(this.draft, this.untouched)) return this.draftTarget.hidden = false

    // The browser has filled the form in again by itself.
    this.changedValue = true
    this.unfoldTyped()
  }

  resume() {
    const { values, ticked, hiddenRows, open } = this.draft
    this.rowLists.forEach((list, number) => {
      const hidden = hiddenRows[number] || []
      while (list.rows().length < hidden.length) list.add.click()
      list.rows().forEach((row, place) => { row.hidden = hidden[place] ?? row.hidden })
    })
    this.element.querySelectorAll("details").forEach((details, place) => { details.open = open[place] ?? details.open })
    const places = {}
    let first
    for (const field of this.fields) {
      if (field.type === "checkbox") {
        field.checked = ticked[`${field.name} ${field.value}`] ?? field.checked
      } else {
        const place = places[field.name] = (places[field.name] ?? -1) + 1
        const value = values[field.name]?.[place] ?? field.value
        if (value !== field.value && field.type !== "hidden") {
          this.unfold(field)
          first ||= field
        }
        field.value = value
      }
    }
    this.unfoldTyped()
    this.dispatch("resumed")
    this.closeOffer(first)
    this.change()
    this.check()
  }

  // What came back must be seen, also when the page it was typed on had it folded.
  unfoldTyped() {
    this.fields.filter((field) => "defaultValue" in field && field.value !== field.defaultValue).forEach((field) => this.unfold(field))
  }

  unfold(field) {
    for (let details = field.closest("details"); details; details = details.parentElement.closest("details")) details.open = true
  }

  discard() {
    this.forget()
    this.closeOffer()
  }

  closeOffer(next = this.element.querySelector("input[type=text]")) {
    this.draftTarget.hidden = true
    next.focus()
  }

  // ---------- Numbers that are saved already ----------

  get numbers() {
    return [...this.phonesTarget.querySelectorAll("input")].map((input) => input.value.trim()).filter(Boolean)
  }

  get answerIsHere() {
    return this.checkedNumbers === this.numbers.join()
  }

  get alreadySaved() {
    return this.savedTarget.textContent.trim()
  }

  // While typing: whoever goes from the number straight to "save" would never see
  // an answer that is only asked for when the field is left.
  checkSoon() {
    clearTimeout(this.checkTimer)
    this.checkTimer = setTimeout(() => this.check(), PAUSE)
  }

  async check() {
    clearTimeout(this.checkTimer)
    const { numbers } = this
    if (this.answerIsHere) return

    const query = new URLSearchParams(new URL(this.checkUrlValue, location.origin).search)
    if (this.exceptValue) query.set("except", this.exceptValue)
    query.append("check[]", "")
    numbers.forEach((number) => query.append("check[]", number))

    this.request?.abort()
    this.request = new AbortController()
    try {
      const signal = AbortSignal.any([this.request.signal, AbortSignal.timeout(PATIENCE)])
      const response = await fetch(`${this.checkUrlValue.split("?")[0]}?${query}`, { signal })
      if (!response.ok || response.redirected) return

      this.savedTarget.innerHTML = await response.text()
      this.checkedNumbers = numbers.join()
    } catch {
      // Only a hint: without it the form is as good as before.
    }
  }
}
