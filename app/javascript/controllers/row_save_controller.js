import { Controller } from "@hotwired/stimulus"
import { announce } from "lib/announce"

// After a row is saved the next one comes under the same finger. The second half
// of an impatient double tap must not save that one too.
const PAUSE = 400

// A list of cards to correct, each row with a small form of its own that posts
// to the contact's page. The user stays in the list: the row says what was saved
// and the next one gets the focus. Without this script, or when the server
// refuses the change, the form is sent as usual and its page explains.
export default class extends Controller {
  static targets = ["row", "more", "pages"]

  async save(event) {
    event.preventDefault()
    const form = event.target
    const button = event.submitter || form.querySelector("button")
    if (event.timeStamp - (this.movedAt || -PAUSE) < PAUSE || button.disabled || this.unchanged(form)) return

    button.disabled = true
    if (await this.accepted(form)) this.showSaved(form)
    else form.submit()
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
  // redirect to anywhere else (the login page) is no success.
  async accepted(form) {
    try {
      const response = await fetch(form.action, { method: "POST", body: new FormData(form) })
      return response.ok && response.redirected && new URL(response.url).pathname === new URL(form.action).pathname
    } catch {
      return false
    }
  }

  showSaved(form) {
    const row = form.closest("li")
    const place = form.querySelector("button").getBoundingClientRect().top
    const values = [...form.querySelectorAll("input:not([type=hidden])")].map((input) => input.value.trim()).filter(Boolean)
    const name = row.querySelector("[data-name]")
    if (form.querySelector("[data-written]")) row.querySelector(".row__sub").textContent = values.join(" · ")
    else name.textContent = values.join(" ")

    form.hidden = true
    const saved = row.querySelector("[data-saved]")
    saved.hidden = false
    announce(`${name.textContent}: ${saved.textContent.trim()}`)

    // The page after this one would skip as many cards as were saved here.
    this.moreTarget.hidden = false
    this.pagesTarget.hidden = true

    const next = this.rowTargets.slice(this.rowTargets.indexOf(row) + 1).find((other) => !other.querySelector("form").hidden)
    this.moveTo(next, place)
  }

  // To what is still to be typed, else to the button.
  moveTo(row, place) {
    this.movedAt = performance.now()
    if (!row) return this.moreTarget.querySelector("a").focus()

    const button = row.querySelector("form button")
    const field = row.querySelector("input:not([type=hidden])")
    const typed = field.dataset.written === undefined ? field.value : field.value !== field.dataset.written
    const target = typed ? button : field
    target.focus({ preventScroll: true })
    window.scrollBy(0, button.getBoundingClientRect().top - place)
  }
}
