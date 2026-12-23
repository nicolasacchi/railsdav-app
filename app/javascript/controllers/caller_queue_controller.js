import { Controller } from "@hotwired/stimulus"

const FRAME = "callers"
// After a decision the next caller comes under the same finger. The rest of an
// impatient double tap must not decide about that one too.
const PAUSE = 500

// The queue of callers to decide about. A decision reloads the frame with the
// queue: the next caller then gets the focus, and the number in the navigation,
// which stands outside the frame, follows.
export default class extends Controller {
  static targets = ["caller", "empty", "count"]

  remember(event) {
    const form = event.target
    if (form.dataset.turboFrame === FRAME) this.place = this.callerTargets.indexOf(form.closest("[data-caller-queue-target=caller]"))
  }

  // Every further tap starts the pause again: it ends when the finger rests.
  // event.timeStamp is the moment of the tap, also when the page was busy then.
  rest(event) {
    if (!(event.timeStamp - this.tappedAt < PAUSE) || !event.target.closest("form")) return

    this.tappedAt = event.timeStamp
    event.preventDefault()
    event.stopPropagation()
  }

  moveOn(event) {
    if (event.target.id !== FRAME) return

    this.tappedAt = performance.now()
    this.updateNavigation()
    const next = this.callerTargets[Math.min(this.place ?? 0, this.callerTargets.length - 1)]
    if (next) next.focus()
    else if (this.hasEmptyTarget) this.emptyTarget.focus()
  }

  updateNavigation() {
    const badge = document.querySelector('.nav-link[aria-current="page"] .count--new')
    if (!badge || !this.hasCountTarget) return

    const { number, words } = this.countTarget.dataset
    if (number === "0") return badge.remove()

    const spoken = badge.querySelector(".visually-hidden")
    spoken.textContent = ` ${words}`
    badge.replaceChildren(number > 99 ? "99+" : number, spoken)
  }
}
