import { Controller } from "@hotwired/stimulus"

const OFF = "keyboard-shortcuts-off"
const FIELDS = "input:not([type=checkbox], [type=radio]), textarea, select, [contenteditable]"

// The keys of the contact list, for desktops: contact_lists/_keys lists them.
// Never while the user is typing or something lies over the page.
export default class extends Controller {
  static targets = ["help", "switch", "new"]

  connect() {
    this.switchTarget.checked = !localStorage.getItem(OFF)
  }

  // Whoever controls the computer by voice, or often hits a key by mistake.
  turn() {
    if (this.switchTarget.checked) localStorage.removeItem(OFF)
    else localStorage.setItem(OFF, "1")
  }

  press(event) {
    const { key, target } = event
    if (event.defaultPrevented || event.isComposing || event.ctrlKey || event.metaKey || event.altKey) return
    if (document.querySelector("dialog[open], :popover-open")) return

    // In a box Enter would send the form of the selection.
    if (key === "Enter" && target.matches(".contact-row__check input")) {
      return this.act(event, () => this.row.querySelector(".contact-row__name[href]")?.click())
    }

    // Out of the form, then out of the contact to its row. When the focus is in
    // neither, Escape ends the selection first, if there is one.
    if (key === "Escape" && (this.list.detailTarget.contains(target) || (target === document.body && !this.selecting))) {
      return this.act(event, () => this.list.leaveForm() || this.list.leaveDetail())
    }

    const step = { ArrowDown: 1, ArrowUp: -1 }[key]
    if (step) {
      // Elsewhere the arrows scroll, or go from letter to letter. Down in the
      // search field leads to what was found.
      const inList = target === document.body || this.list.resultsTarget.contains(target)
      if (inList || (step === 1 && target === this.list.queryTarget)) this.act(event, () => this.step(step))
      return
    }
    if (target.closest(FIELDS) || !this.switchTarget.checked) return

    const action = {
      "/": () => this.search(),
      j: () => this.step(1),
      k: () => this.step(-1),
      e: () => this.edit(),
      n: () => this.create(),
      x: () => this.select(),
      "?": () => this.helpTarget.showPopover()
    }[key]
    if (action) this.act(event, action)
  }

  act(event, action) {
    event.preventDefault()
    action()
  }

  get list() {
    return this.application.getControllerForElementAndIdentifier(this.element, "contact-list")
  }

  get selecting() {
    return this.element.matches(".is-selecting, .has-selection")
  }

  get row() {
    return document.activeElement.closest(".contact-row")
  }

  search() {
    this.list.queryTarget.focus()
    this.list.queryTarget.select()
  }

  // From the row that has the focus, else from the contact that is open, else
  // from the first row on the screen.
  step(by) {
    const { list } = this
    if (!list.total) return

    const from = this.row || list.resultsTarget.querySelector(".contact-row__name[aria-current]")?.closest(".contact-row")
    let index = list.position
    if (this.aim !== undefined) index = this.aim + by
    else if (from) index = list.indexOf(from) + by
    this.go(Math.min(Math.max(index, 0), list.total - 1))
  }

  // A held key asks for the next row before this one is there.
  async go(index) {
    this.aim = index
    const row = await this.list.rowAt(index)
    if (this.aim !== index) return

    this.aim = undefined
    const target = row?.querySelector(".contact-row__name[href]") || row?.querySelector("input")
    target?.focus({ preventScroll: true })
    row?.scrollIntoView({ block: "nearest" })
  }

  select() {
    if (this.row) this.application.getControllerForElementAndIdentifier(this.element, "selection").toggleRow(this.row)
  }

  edit() {
    const contact = this.row?.querySelector(".contact-row__name[href]")?.href || this.list.openPath
    if (!contact) return

    const url = new URL(contact, location.origin)
    const path = `${url.pathname.split("/").slice(0, 5).join("/")}/edit${url.search}`
    if (!this.list.desktop.matches) return location.assign(path)

    this.list.entering = true
    this.list.show(path)
  }

  create() {
    if (!this.hasNewTarget) return

    this.newTarget.click()
    document.querySelector(":popover-open .menu__item")?.focus()
  }
}
