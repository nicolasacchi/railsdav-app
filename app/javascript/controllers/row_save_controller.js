import { Controller } from "@hotwired/stimulus"
import { announce } from "lib/announce"

// After a row is saved the next one comes under the same finger. The second half
// of an impatient double tap must not save that one too.
const PAUSE = 400

// A list of cards to correct, each row with a small form of its own that posts
// to the contact's page. The user stays in the list: the row says what was saved
// and the next one gets the focus. Without this script, or when the server
// refuses the change for another reason than a wrong number, the form is sent as
// usual and its page explains.
export default class extends Controller {
  static targets = ["row", "ways", "place", "next", "finished"]
  // +from+: where the cards after these start.
  static values = { from: Number, total: Number }

  save(event) {
    event.preventDefault()
    if (event.timeStamp - (this.movedAt || -PAUSE) < PAUSE) return

    this.store(event.target, event.submitter, { move: true })
  }

  // True when the card is saved, false when something is left to do in the row.
  async store(form, button = null, { move = false } = {}) {
    button ||= form.querySelector("button:not([data-anyway])")
    if (button.disabled || this.unchanged(form)) return false

    // Before the button is switched off: its value counts.
    const body = new FormData(form, button)
    button.disabled = true
    const answer = await this.send(form, body)
    button.disabled = false
    if (answer.saved) {
      this.showSaved(form, { move, leaves: !button.matches("[data-anyway]") })
      return true
    }
    if (!answer.refused?.length) {
      this.sent = true
      form.submit()
      return false
    }
    this.refuse(form, answer.refused)
    return false
  }

  // A number that nobody corrected: saving it would change nothing.
  unchanged(form) {
    const fields = [...form.querySelectorAll("[data-written]")]
    if (fields.length === 0 || fields.some((field) => field.value.trim() !== field.dataset.written)) return false

    const [field] = fields
    field.setCustomValidity(field.dataset.unchanged)
    field.reportValidity()
    field.addEventListener("input", () => field.setCustomValidity(""), { once: true })
    return true
  }

  // The contact's page is where the server sends the browser after a change; a
  // redirect to anywhere else (the login page) is no success. The form that comes
  // back marks the numbers it does not take.
  async send(form, body) {
    try {
      const response = await fetch(form.action, { method: "POST", body })
      if (response.status === 422 && form.querySelector("[data-written]")) {
        const page = new DOMParser().parseFromString(await response.text(), "text/html")
        return { refused: [...page.querySelectorAll('[name="phones[][value]"][aria-invalid]')].map((field) => field.value) }
      }
      return { saved: response.ok && response.redirected && new URL(response.url).pathname === new URL(form.action).pathname }
    } catch {
      return {}
    }
  }

  // Nothing was saved: says so at the number, and that the old one is still there.
  refuse(form, numbers) {
    let first = null
    for (const field of form.querySelectorAll("[data-written]")) {
      const wrong = numbers.includes(field.value.trim())
      const error = field.parentElement.querySelector("[data-refused]")
      error.hidden = !wrong
      field.toggleAttribute("aria-invalid", wrong)
      if (!wrong) continue

      field.setAttribute("aria-invalid", "true")
      error.textContent = error.dataset.refused.replace("{typed}", () => field.value.trim()).replace("{written}", () => field.dataset.written)
      first ||= field
    }
    // Perhaps an extension at work. What has no digit is no number at all.
    form.querySelector("[data-anyway]").hidden = !numbers.every((number) => /\d/.test(number))
    first?.focus()
    first?.select()
  }

  showSaved(form, { move, leaves }) {
    const row = form.closest("li")
    const place = form.querySelector("button").getBoundingClientRect().top
    const values = [...form.querySelectorAll("input:not([type=hidden])")].map((input) => input.value.trim()).filter(Boolean)
    const name = row.querySelector("[data-name]")
    if (form.querySelector("[data-written]")) row.querySelector(".row__sub").textContent = values.join(" · ")
    else name.textContent = values.join(" ")

    form.hidden = true
    const saved = row.querySelector("[data-saved]")
    saved.hidden = false
    announce(`${name.textContent}: ${saved.querySelector("p").textContent.trim()}`)
    // A number that is still wrong keeps its card in the list.
    if (leaves) this.closeGap()

    if (move) this.moveTo(this.open.find((other) => row.compareDocumentPosition(other) & Node.DOCUMENT_POSITION_FOLLOWING), place)
  }

  // The rows that are not saved.
  get open() {
    return this.rowTargets.filter((row) => !row.querySelector("form").hidden)
  }

  // The saved card is no longer in the list, so those after these start one earlier.
  closeGap() {
    this.fromValue -= 1
    this.totalValue -= 1
    if (this.hasPlaceTarget) this.placeTarget.hidden = true
    if (this.hasNextTarget) {
      const url = new URL(this.nextTarget.href)
      url.searchParams.set("from", this.fromValue)
      this.nextTarget.href = url
    } else {
      this.finishedTarget.hidden = false
    }
  }

  // To what is still to be typed, else to the button.
  moveTo(row, place) {
    this.movedAt = performance.now()
    if (!row) return (this.hasNextTarget ? this.nextTarget : this.finishedTarget).focus()

    const button = row.querySelector("form button")
    const field = row.querySelector("input:not([type=hidden])")
    const typed = field.dataset.written === undefined ? field.value : field.value !== field.dataset.written
    const target = typed ? button : field
    target.focus({ preventScroll: true })
    window.scrollBy(0, button.getBoundingClientRect().top - place)
  }

  // ---------- Leaving ----------

  // The rows in which somebody typed something and did not save it.
  get typed() {
    return this.open.filter((row) => {
      return [...row.querySelectorAll("input:not([type=hidden])")].some(({ value, defaultValue, dataset }) => {
        return value.trim() !== defaultValue.trim() && value.trim() !== dataset.written
      })
    })
  }

  // To the cards before or after these: what was typed is saved first. A row that
  // cannot be saved says why, and the user stays.
  async go(event) {
    const link = event.currentTarget
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || !this.typed.length) return

    event.preventDefault()
    for (const row of this.typed) {
      const form = row.querySelector("form")
      if (!form.reportValidity() || !await this.store(form)) return
    }
    location.assign(link.href)
  }

  // Any other way out: the browser asks in its own words.
  leaving(event) {
    if (!this.sent && this.typed.length) event.preventDefault()
  }
}
