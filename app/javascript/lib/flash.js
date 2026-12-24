// A <turbo-frame> takes only its own part out of an answer. The messages stand
// beside it (layouts/turbo_rails/frame) and are moved into the page from here.

const KEPT = "flash"

function toastsIn(html) {
  return new DOMParser().parseFromString(html, "text/html").querySelectorAll("#flash > .toast")
}

function show(html) {
  const toasts = toastsIn(html)
  if (toasts.length) document.getElementById("flash").replaceChildren(...toasts)
}

export function forgetNoAnswer() {
  document.querySelector("#flash > .toast[data-no-answer]")?.remove()
}

// The server cannot be reached, or something broke there. What is on the page
// stays, with everything that was typed.
export function sayNoAnswer() {
  const template = document.getElementById("no-answer")
  document.getElementById("flash").replaceChildren(template.content.cloneNode(true))
}

// A word about something that happened on the page alone. A message that is there
// already stays: it may have a button.
export function say(text) {
  const flash = document.getElementById("flash")
  const toast = document.createElement("div")
  toast.className = "toast"
  toast.dataset.controller = "toast"
  toast.dataset.toastShownValue = 2500
  toast.dataset.said = ""
  toast.innerHTML = '<div class="flash" role="status"></div>'
  toast.firstChild.textContent = text
  flash.querySelector("[data-said]")?.remove()
  flash.append(toast)
}

export function showFlashOfFrames() {
  document.addEventListener("turbo:frame-render", async (event) => {
    forgetNoAnswer()
    show(await event.detail.fetchResponse.responseHTML)
  })

  // Not for a link that is only being looked at (Turbo loads it ahead), nor for a
  // frame that asks again by itself.
  document.addEventListener("turbo:fetch-request-error", ({ target }) => {
    if (target.matches("form, turbo-frame") && !target.querySelector("[data-controller~=frame-reload]")) sayNoAnswer()
  })

  // The answer is another page (the contact is gone, the session is over): go
  // there. Its message has been used up by this answer, so it is taken along.
  document.addEventListener("turbo:frame-missing", async (event) => {
    event.preventDefault()
    const { response } = event.detail
    if (response.status >= 500) return sayNoAnswer()
    const html = await response.clone().text()
    if (toastsIn(html).length) sessionStorage.setItem(KEPT, html)
    location.href = response.url
  })

  const kept = sessionStorage.getItem(KEPT)
  if (kept) {
    sessionStorage.removeItem(KEPT)
    show(kept)
  }
}
