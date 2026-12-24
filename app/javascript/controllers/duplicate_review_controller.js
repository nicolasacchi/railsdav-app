import { Controller } from "@hotwired/stimulus"

// The next person comes under the same finger. The rest of an impatient double
// tap must not decide about that one too.
const PAUSE = 500

// One case after the other from the keyboard: left and right choose the card to
// keep, Enter merges, down goes on to the next person and up back. Shows what
// comes out of the choice. The page works without it, one button at a time.
export default class extends Controller {
  static targets = ["form", "choice", "outcome", "previous"]

  connect() {
    this.shownAt = performance.now()
    if (matchMedia("(hover: hover) and (pointer: fine)").matches) this.chosen?.focus({ preventScroll: true })
    // The browser may have kept another choice from before.
    this.choose()
  }

  get chosen() {
    return this.choiceTargets.find((choice) => choice.checked)
  }

  choose() {
    this.outcomeTargets.forEach((outcome) => { outcome.hidden = outcome.dataset.keeper !== this.chosen?.value })
  }

  // Every further tap starts the pause again: it ends when the finger rests.
  rest(event) {
    // Of the clicks only the way to the next person; a button sends a form.
    if (event.type === "click" && event.target.closest("a")?.id !== "review-skip") return
    if (performance.now() - this.shownAt > PAUSE) return

    this.shownAt = performance.now()
    event.preventDefault()
  }

  key(event) {
    const { key, target } = event
    if (event.ctrlKey || event.metaKey || event.altKey || event.shiftKey || document.querySelector("dialog[open]")) return

    // Only where the arrows do nothing else: a long comparison scrolls with them.
    const onChoice = this.choiceTargets.includes(target)
    if (key === "ArrowLeft" || key === "ArrowRight") {
      if (onChoice || target === document.body) this.move(key === "ArrowRight" ? 1 : -1)
      else return
    } else if (onChoice && key === "ArrowDown" && document.getElementById("review-skip")) {
      document.getElementById("review-skip").click()
    } else if (onChoice && key === "ArrowUp") {
      if (this.hasPreviousTarget) this.previousTarget.click()
    } else if (key === "Enter" && (onChoice || target === document.body)) {
      // A key that is held down must not merge the next ones too.
      if (!event.repeat) this.formTarget.requestSubmit(document.getElementById("review-merge-button"))
    } else {
      return
    }
    event.preventDefault()
  }

  move(step) {
    const choices = this.choiceTargets
    const next = choices[(choices.indexOf(this.chosen) + step + choices.length) % choices.length]
    next.checked = true
    next.focus()
    this.choose()
  }
}
