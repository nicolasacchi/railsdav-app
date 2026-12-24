import { Controller } from "@hotwired/stimulus"

// Lines of a card that are nobody else's business: notes and groups. In the
// encoding of old phones a "=" at the end says that the text goes on.
const PRIVATE = /^(?:[\w-]+\.)?(?:NOTE|CATEGORIES)(?:;[^:\r\n]*QUOTED-PRINTABLE[^:\r\n]*:(?:.*=\r?\n)*.*|[;:].*(?:\r?\n[ \t].*)*)\r?\n/gim
const PHOTO = /^((?:[\w-]+\.)?PHOTO[^:\r\n]*:).*(?:\r?\n[ \t].*)*/gim

// The menu of a contact's page. Its entries are links to a page or buttons that
// work without a script; with it they open a sheet in place of the menu.
export default class extends Controller {
  static targets = ["menu", "raw", "photo"]
  static values = { name: String, text: String, card: String, photoText: String }

  open(event) {
    event.preventDefault()
    if (this.menuTarget.matches(":popover-open")) this.menuTarget.hidePopover()
    const sheet = document.getElementById(event.params.sheet)
    sheet.showPopover()
    const first = sheet.querySelector(".sheet__body :is(button:not([hidden]), input:not([type=hidden]), a, [tabindex])")
    // The code holds nothing to press: then the button that closes the sheet.
    const next = first || sheet.querySelector("button")
    next.focus()
  }

  disconnect() {
    removeEventListener("popstate", this.backFromPhoto)
  }

  // On a phone the large photo is like a page of its own: "back" closes it. Beside
  // the list the history belongs to the list.
  photoToggled({ newState }) {
    if (this.element.closest("[data-controller~=contact-list]")) return

    if (newState === "open") {
      // Turbo loads the page anew on a step back to an entry it has marked.
      history.replaceState({}, "")
      history.pushState({ photo: true }, "")
      addEventListener("popstate", this.backFromPhoto)
    } else {
      removeEventListener("popstate", this.backFromPhoto)
      if (history.state?.photo) history.back()
    }
  }

  backFromPhoto = () => this.photoTarget.hidePopover()

  // A card can hold a photo of a megabyte, so it is fetched when it is asked for.
  async raw(event) {
    this.open(event)
    try {
      const card = await this.card()
      this.rawTarget.textContent = card.replace(PHOTO, (all, head) => {
        return all.length < 200 ? all : head + this.photoTextValue.replace("{n}", Math.round(all.length * 0.75 / 1024))
      })
    } catch {
      this.rawTarget.textContent = this.rawTarget.dataset.failed
    }
  }

  async share(event) {
    event.preventDefault()
    try {
      await navigator.share(await this.shared())
    } catch (error) {
      // Not "I changed my mind", but a browser that cannot: the QR code instead.
      if (error.name !== "AbortError") this.open(event)
    }
  }

  async shared() {
    const text = { title: this.nameValue, text: this.textValue }
    // Browsers made from Chromium refuse to send a vCard, and say so too late.
    if (navigator.userAgentData || !navigator.canShare) return text

    const card = (await this.card()).replace(PRIVATE, "")
    const name = this.nameValue.replace(/[\\/:*?"<>|]/g, " ").trim()
    const files = [new File([card], `${name}.vcf`, { type: "text/vcard" })]
    return navigator.canShare({ files }) ? { files } : text
  }

  async card() {
    const response = await fetch(this.cardValue)
    if (!response.ok || response.redirected) throw new Error(`${response.status} for ${this.cardValue}`)
    return response.text()
  }
}
