import { Controller } from "@hotwired/stimulus"
import { DESKTOP, contactPath, placeInHistory } from "lib/beside_list"
import { sayNoAnswer, forgetNoAnswer } from "lib/flash"

const KEPT = "contact-list"
// Rows that only fly past are not worth a request.
const SETTLE = 80
const RETRY = 3000

// The same for the contact's page and for the ones below it, such as its form.
// Two books can have contacts of the same address; ?ab= tells them apart.
function contactKey(href) {
  const url = new URL(href, location.origin)
  return `${url.pathname.split("/").slice(0, 5).join("/")} ${url.searchParams.get("ab") || ""}`
}

function listPath(href) {
  const url = new URL(href, location.origin)
  url.searchParams.delete("page")
  return url.pathname + url.search
}

// Two addresses of the same list, whatever the order of the filters in them.
function listKey(path) {
  return [...new URL(path, location.origin).searchParams].map((pair) => pair.join("=")).sort().join("&")
}

function pause(time, signal) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(resolve, time)
    signal.addEventListener("abort", () => { clearTimeout(timer); reject(signal.reason) }, { once: true })
  })
}

// The contact list. The server sends the rows of one page and an empty block of
// the right height for every other one; blocks are filled when they come near
// the screen. From 1024 px a contact opens in the panel beside the list and the
// address of the page becomes the contact's.
export default class extends Controller {
  static targets = ["head", "scroller", "results", "block", "detail", "query", "noAnswer"]
  static values = { rowsUrl: String, pageSize: Number }

  connect() {
    this.loading = new Map()
    this.listUrl = listPath(location.href)

    this.headSize = new ResizeObserver(() => {
      this.element.style.setProperty("--list-top", `${this.headTarget.offsetHeight}px`)
    })
    this.headSize.observe(this.headTarget)
    this.desktop = matchMedia(DESKTOP)
    this.desktop.addEventListener("change", this.resized)
    // Turbo answers a step back to an entry it has marked by replacing the whole
    // page, and it hears of the step first: so no entry of the list keeps its mark.
    this.place = placeInHistory()
    this.mark(this.state)
    addEventListener("popstate", this.stepped)
    addEventListener("pagehide", this.keepPlace)
    // Scrolling does not bubble; the capture sees the window and the scroller.
    addEventListener("scroll", this.scrolled, { capture: true, passive: true })

    this.arrange()
    this.returnToPlace()
    this.openAddress()
  }

  disconnect() {
    this.observer?.disconnect()
    this.headSize.disconnect()
    this.desktop.removeEventListener("change", this.resized)
    removeEventListener("popstate", this.stepped)
    removeEventListener("pagehide", this.keepPlace)
    removeEventListener("scroll", this.scrolled, { capture: true })
    for (const request of this.loading.values()) request.abort()
    this.request?.abort()
  }

  // ---------- Filling the blocks ----------

  // Without room for both, what is open in the panel goes on as a page of its own,
  // whose address the browser shows already. A form with changes stays, in the place
  // of the list (page_contact_list.css).
  resized = () => {
    if (!this.desktop.matches && this.openPath && !this.unsavedForm) return location.reload()

    this.arrange()
  }

  arrange = () => {
    this.observer?.disconnect()
    this.observer = new IntersectionObserver((entries) => this.passed(entries), {
      root: this.desktop.matches ? this.scrollerTarget : null, rootMargin: "250% 0px"
    })
    this.blockTargets.forEach((block) => this.watch(block))
    this.tellPosition()
    // Not loading="lazy": Turbo then misses a contact opened during the first load.
    if (this.desktop.matches && !this.detailTarget.src) this.showOverview()
  }

  blockTargetConnected(block) {
    this.watch(block)
  }

  blockTargetDisconnected(block) {
    this.observer?.unobserve(block)
    this.loading.get(block)?.abort()
  }

  watch(block) {
    if (block.dataset.url) this.observer?.observe(block)
  }

  passed(entries) {
    for (const { target, isIntersecting } of entries) {
      if (isIntersecting) this.fill(target, SETTLE)
      else this.loading.get(target)?.abort()
    }
  }

  async fill(block, delay = 0) {
    if (!block.dataset.url || this.loading.has(block)) return

    const request = new AbortController()
    this.loading.set(block, request)
    try {
      request.settling = delay > 0
      if (delay) await pause(delay, request.signal)
      request.settling = false
      block.innerHTML = await this.read(block.dataset.url, request.signal)
      this.observer.unobserve(block)
      block.classList.remove("is-waiting")
      block.removeAttribute("aria-hidden")
      delete block.dataset.url
      this.markOpen()
      this.dispatch("filled", { detail: { block } })
    } catch {
      // Observing it again reports at once whether it is still near the screen.
      if (!request.signal.aborted) {
        setTimeout(() => { this.observer.unobserve(block); if (block.isConnected) this.watch(block) }, RETRY)
      }
    } finally {
      this.loading.delete(block)
    }
  }

  // For a selection across blocks that have not been on the screen.
  async fillBetween(first, last) {
    const blocks = this.blockTargets
    const [from, to] = [blocks.indexOf(first), blocks.indexOf(last)].sort((a, b) => a - b)
    for (const block of blocks.slice(from, to + 1)) {
      if (this.loading.get(block)?.settling) this.loading.get(block).abort()
      while (this.loading.has(block)) await new Promise((resolve) => setTimeout(resolve, 10))
      await this.fill(block)
    }
  }

  async read(url, signal) {
    const response = await fetch(url, { signal, headers: { "X-Requested-With": "XMLHttpRequest" } })
    // Signed out meanwhile: the page itself says so, and nothing else happens here.
    if (response.redirected) {
      location.reload()
      return new Promise(() => {})
    }
    if (!response.ok) throw new Error(`${response.status} for ${url}`)
    return response.text()
  }

  get total() {
    return Number(this.blockTargets[0]?.dataset.total || 0)
  }

  indexOf(row) {
    return this.blockTargets.indexOf(row.parentElement) * this.pageSizeValue + [...row.parentElement.children].indexOf(row)
  }

  // Also a row that has not been on the screen.
  async rowAt(index) {
    const block = this.blockTargets[Math.floor(index / this.pageSizeValue)]
    if (block) await this.fillBetween(block, block)
    return block?.children[index % this.pageSizeValue]
  }

  // ---------- Another list in the same page ----------

  // A filter of the sidebar, the sheet or the chips: the contact beside the list
  // stays, and so does the sheet, to choose another one.
  filter(event) {
    const link = event.target.closest("a[data-list-link]")
    if (!link || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return

    event.preventDefault()
    link.setAttribute("aria-busy", "true")
    const { listLink } = link.dataset
    const part = link.closest("[id^=contact-]").id
    this.load(link.href).then((loaded) => {
      if (!loaded) return link.removeAttribute("aria-busy")

      this.queryTarget.value = new URL(link.href).searchParams.get("q") || ""
      this.push(this.listUrl)
      const place = document.getElementById(part)
      const again = [...place.querySelectorAll("a[data-list-link]")].find((other) => other.dataset.listLink === listLink)
      const next = again || (place.matches("[tabindex]") ? place : null)
      next?.focus({ preventScroll: true })
    })
  }

  search({ detail: { url } }) {
    this.load(url).then((loaded) => {
      if (loaded) this.mark(this.state, this.listUrl)
    })
  }

  // Puts the list of another address in place. +keep+: it is the same list, read
  // again after a change.
  async load(url, { keep = false } = {}) {
    this.request?.abort()
    const request = this.request = new AbortController()
    const index = keep ? this.position : 0
    const query = new URL(url, location.origin).searchParams
    query.set("parts", Math.floor(index / this.pageSizeValue) + 1)

    let html
    try {
      html = await this.read(`${this.rowsUrlValue}?${query}`, request.signal)
    } catch {
      // Not the way to the page itself: Firefox also ends a request like this when
      // the user leaves for a contact, and would be sent back here.
      if (!request.signal.aborted) sayNoAnswer()
      return false
    }
    forgetNoAnswer()

    const unfolded = [...document.querySelectorAll("details[data-fold][open]")].map((details) => details.dataset.fold)
    const answer = new DOMParser().parseFromString(html, "text/html")
    for (const part of answer.querySelectorAll("template[data-part]")) {
      document.getElementById(part.dataset.part)?.replaceChildren(document.importNode(part.content, true))
    }
    for (const name of unfolded) document.querySelector(`details[data-fold="${name}"]`)?.setAttribute("open", "")
    this.listUrl = listPath(url)
    this.markOpen()
    if (!keep) this.scroller.scrollTop = 0
    this.tellPosition()
    this.dispatch("loaded", { detail: { keep } })
    return true
  }

  // ---------- Where the list stands ----------

  scrolled = (event) => {
    if (event.target !== document && event.target !== this.scrollerTarget) return
    this.frame ??= requestAnimationFrame(() => { this.frame = null; this.tellPosition() })
  }

  tellPosition() {
    const { scrollTop, clientHeight, scrollHeight } = this.scroller
    this.dispatch("position", { detail: { index: this.position, atEnd: scrollTop + clientHeight >= scrollHeight - 1 } })
  }

  jump({ detail: { index } }) {
    this.scrollToRow(index)
  }

  // The number of the topmost visible row, from 0.
  get position() {
    // Half a pixel off, as after zooming, is still the same row.
    return Math.max(0, Math.floor(this.distance / this.rowHeight + 0.02))
  }

  // How far the first row is above the visible part of the list.
  get distance() {
    const top = this.desktop.matches ? this.scrollerTarget.getBoundingClientRect().top : this.headTarget.getBoundingClientRect().bottom
    return top - this.resultsTarget.getBoundingClientRect().top
  }

  get rowHeight() {
    return parseFloat(getComputedStyle(this.element).getPropertyValue("--row-h"))
  }

  get scroller() {
    return this.desktop.matches ? this.scrollerTarget : document.scrollingElement
  }

  scrollToRow(index) {
    this.scroller.scrollTop += index * this.rowHeight - this.distance
  }

  keepPlace = () => {
    const place = { list: listKey(this.listUrl), row: this.distance / this.rowHeight, returning: this.returning }
    sessionStorage.setItem(KEPT, JSON.stringify(place))
  }

  // A form is sent whose answer is this list again: a change to several contacts,
  // "undo" in the message about one, or a decision beside the list.
  leaveForChange({ target }) {
    if (!target.elements.return_to || !target.matches("#selection-form, #flash form, .overview form")) return
    this.returning = true
    target.elements.return_to.value = this.listUrl
  }

  // Back from a contact, by the browser's button or a link, or after a change to
  // several: the list is where it was. Otherwise ?page= counts, unless the address names a letter.
  returnToPlace() {
    const kept = JSON.parse(sessionStorage.getItem(KEPT) || "null")
    const back = kept?.returning || performance.getEntriesByType("navigation")[0]?.type === "back_forward" || contactPath(document.referrer)
    if (kept && back && kept.list === listKey(this.listUrl)) return this.scrollToRow(kept.row)

    const page = Number(new URLSearchParams(location.search).get("page"))
    if (page > 1 && !location.hash) this.scrollToRow((page - 1) * this.pageSizeValue)
  }

  // ---------- The contact beside the list ----------

  // "/contacts#/addressbooks/…": from the page of that contact itself (lib/beside_list),
  // whose place in the history this takes, or an address from before contacts had
  // their own in the list.
  openAddress() {
    const path = contactPath(location.hash.slice(1))
    if (!path) return
    if (!this.desktop.matches) return location.replace(path)

    const returning = contactPath(document.referrer) === path
    this.mark(this.state, returning ? path : this.listUrl)
    this.show(path)
    if (!returning) this.push(path)
  }

  open(event) {
    const link = event.target.closest(".contact-row__name[href], .favourite[data-opens]")
    if (!link || !this.desktop.matches || event.defaultPrevented) return
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return

    event.preventDefault()
    const path = contactPath(link.href)
    // Enter and not the mouse: the keyboard goes on in the contact.
    this.entering = event.detail === 0
    if (path !== this.openPath) this.push(path)
    this.show(path)
  }

  show(path) {
    this.openPath = path
    if (this.detailTarget.getAttribute("src") === path) this.detailTarget.reload()
    else this.detailTarget.src = path
    this.markOpen()
  }

  close() {
    this.openPath = null
    this.showOverview()
    this.markOpen()
  }

  // The list answers a request of the panel with what there is to do.
  showOverview() {
    this.detailTarget.src = this.rowsUrlValue.replace(/\/rows$/, "")
  }

  detailSubmitted({ target, detail }) {
    this.changing = true
    if (this.detailTarget.contains(target)) this.lost = detail.formSubmission.submitter
  }

  detailLeaves() {
    if (this.detailTarget.contains(document.activeElement)) this.lost ??= document.activeElement
  }

  // No answer, or only that something broke. The contact that was there before
  // would be taken for the one that was asked for; a form stays as it is, and
  // lib/flash says what happened.
  detailFailed(event) {
    const answered = event.type === "turbo:frame-missing"
    if (answered && event.detail.response.status < 500) return

    const asked = event.target === this.detailTarget && !this.changing
    this.changing = false
    this.lost = null
    if (!asked) return

    event.preventDefault()
    event.stopPropagation()
    this.detailTarget.replaceChildren(this.noAnswerTarget.content.cloneNode(true))
    this.showFocus()
  }

  askAgain() {
    this.detailTarget.reload()
  }

  // Also after a link or a form inside the panel.
  detailLoaded() {
    const path = contactPath(this.detailTarget.src)
    const shown = path && contactKey(path)
    if (shown !== this.shown) this.detailTarget.parentElement.scrollTop = 0
    this.shown = shown
    this.showFocus()
    // What the panel shows while no contact is open.
    if (!path && !this.changing) return

    this.openPath = path
    if (!path) {
      // The contact was deleted.
      this.mark(this.state, this.listUrl)
    } else if (path !== location.pathname + location.search) {
      this.push(path)
    }
    if (this.changing) this.load(this.listUrl, { keep: true })
    this.changing = false
    this.markOpen()
  }

  // The control that had the focus has gone with the old content. The same one in
  // the new content gets it, else the first field of a form, else the heading.
  showFocus() {
    const { lost, entering, detailTarget: panel } = this
    this.lost = null
    this.entering = false
    const now = document.activeElement
    if (panel.contains(now) || !(entering || (lost && now === document.body))) return

    const again = lost && [...panel.querySelectorAll(lost.localName)].find((other) => {
      return other.textContent === lost.textContent && other.ariaLabel === lost.ariaLabel && other.checkVisibility()
    })
    const field = panel.querySelector(".contact-form :is(input:not([type=hidden], [type=file], [type=checkbox]), textarea)")
    const heading = panel.querySelector(".contact-head__title") || panel.querySelector("h2")
    if (!again && !field) heading?.setAttribute("tabindex", "-1")
    const next = again || field || heading
    next?.focus()
  }

  // Closes the form in the panel, as "Annulla" does. False when there is none.
  leaveForm() {
    const cancel = this.detailTarget.querySelector(".contact-form__bar a")
    cancel?.click()
    return Boolean(cancel)
  }

  // Back to the row of the contact that is open.
  leaveDetail() {
    this.resultsTarget.querySelector(".contact-row__name[aria-current]")?.focus()
  }

  // What an entry of the history holds: the list beside it, and its place among
  // the others, which tells a step back from one forward.
  get state() {
    return { list: this.listUrl, place: this.place }
  }

  mark(state, url = location.href) {
    history.replaceState(state, "", url)
  }

  push(url) {
    this.place += 1
    history.pushState(this.state, "", url)
  }

  // The form in the panel, when it holds changes that are not saved.
  get unsavedForm() {
    const element = this.detailTarget.querySelector("[data-controller~=contact-form]")
    const form = element && this.application.getControllerForElementAndIdentifier(element, "contact-form")
    return form?.changedValue ? form : null
  }

  stepped = (event) => {
    // Turbo has just marked this entry too, here and below.
    if (this.takenBack) {
      this.takenBack = false
      return this.mark(this.state)
    }
    if (this.unsavedForm) return this.askBeforeStep(event.state, this.unsavedForm)
    if (contactPath(location.hash.slice(1))) return this.openAddress()

    const path = contactPath(location.href)
    const list = path ? event.state?.list : listPath(location.href)
    this.place = event.state?.place ?? 0
    this.mark({ list, place: this.place })
    if (list && list !== this.listUrl) {
      this.queryTarget.value = new URL(list, location.origin).searchParams.get("q") || ""
      this.load(list)
    }
    if (path && this.desktop.matches) this.show(path)
    else if (path) location.reload()
    else if (this.openPath) this.close()
  }

  // The browser tells of a step when it is done. It is taken back, and made
  // again once the user agrees to lose the changes.
  async askBeforeStep(state, form) {
    const steps = this.place - state?.place || 1
    this.mark(state)
    this.takenBack = true
    history.go(steps)
    if (await form.mayLeave()) history.go(-steps)
  }

  markOpen() {
    const open = this.openPath && contactKey(this.openPath)
    for (const link of this.resultsTarget.querySelectorAll(".contact-row__name[href]")) {
      if (open && contactKey(link.href) === open) link.setAttribute("aria-current", "true")
      else link.removeAttribute("aria-current")
    }
  }
}
