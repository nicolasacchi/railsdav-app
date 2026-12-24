import { Controller } from "@hotwired/stimulus"

// The thumb index at the edge of the list. Tapping, sliding along it and the
// arrow keys jump to a letter at once; a letter without contacts leads to the
// next one that has some. The letter of the topmost row stands out.
export default class extends Controller {
  static targets = ["letter", "bubble"]

  // It is drawn anew with every search; the list answers with its position.
  connect() {
    this.dispatch("ready")
  }

  follow({ detail: { index, atEnd } }) {
    // The last letters may never get to the top: the list ends before.
    if (atEnd && this.aim) return this.show(this.aim)

    this.aim = null
    const passed = this.letterTargets.filter((letter) => !letter.classList.contains("is-empty") && Number(letter.dataset.position) <= index)
    this.show(passed.at(-1))
  }

  show(current) {
    for (const letter of this.letterTargets) {
      if (letter === current) letter.setAttribute("aria-current", "true")
      else letter.removeAttribute("aria-current")
      // One stop for the Tab key; the arrow keys go on from there.
      letter.tabIndex = letter === current ? 0 : -1
    }
  }

  jump(letter) {
    this.aim = this.letterTargets.find((other) => other.textContent.trim() === letter.dataset.letter)
    this.show(this.aim)
    this.dispatch("jump", { detail: { index: Number(letter.dataset.position) } })
  }

  // ---------- Finger and mouse ----------

  press(event) {
    if (event.button !== 0) return

    event.preventDefault()
    this.element.setPointerCapture(event.pointerId)
    this.sliding = true
    this.slide(event)
  }

  slide(event) {
    if (!this.sliding) return

    const { top, height } = this.element.getBoundingClientRect()
    const place = Math.min(Math.max((event.clientY - top) / height, 0), 0.999)
    const letter = this.letterTargets[Math.floor(place * this.letterTargets.length)]
    this.bubbleTarget.hidden = false
    this.bubbleTarget.style.top = `${place * height}px`
    if (letter === this.under) return

    this.under = letter
    this.bubbleTarget.textContent = letter.dataset.letter
    this.jump(letter)
  }

  release() {
    this.sliding = false
    this.under = null
    this.bubbleTarget.hidden = true
  }

  // The menu a phone opens for a link under a resting finger would end the slide.
  menu(event) {
    event.preventDefault()
  }

  // Enter on a letter; after a tap the list is there already.
  choose(event) {
    const letter = event.target.closest("a")
    if (!letter || event.ctrlKey || event.metaKey || event.shiftKey) return

    event.preventDefault()
    if (event.detail === 0) this.jump(letter)
  }

  move(event) {
    const letters = this.letterTargets.filter((letter) => !letter.classList.contains("is-empty"))
    const at = letters.indexOf(document.activeElement)
    const next = { ArrowDown: at + 1, ArrowUp: at - 1, Home: 0, End: letters.length - 1 }[event.key]
    if (next === undefined) return

    event.preventDefault()
    const letter = letters[Math.min(Math.max(next, 0), letters.length - 1)]
    this.show(letter)
    letter.focus()
    this.jump(letter)
  }
}
