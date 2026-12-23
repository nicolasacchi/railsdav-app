// An impatient second tap would send a form twice: the second answer, "these
// contacts are gone" or "this address is taken", would hide the first, good one.
// Inside a <turbo-frame> Turbo sees to it.

// A download leaves the page as it is, and can be asked for again after this.
const FORGOTTEN = 8000

export function sendFormsOnce() {
  const sent = new Map()

  function forget(form) {
    clearTimeout(sent.get(form)?.timer)
    sent.get(form)?.button?.removeAttribute("aria-disabled")
    sent.delete(form)
  }

  // On the window, after the question of lib/confirm and every other script.
  window.addEventListener("submit", (event) => {
    const { target: form, submitter: button } = event
    if (event.defaultPrevented || form.method !== "post") return
    // Another button of the same form asks for something else.
    if (sent.has(form) && sent.get(form).button === button) return event.preventDefault()

    forget(form)
    button?.setAttribute("aria-disabled", "true")
    sent.set(form, { button, timer: setTimeout(() => forget(form), FORGOTTEN) })
  })

  // The browser's "back" shows the page as it was left.
  window.addEventListener("pageshow", () => [...sent.keys()].forEach(forget))
}
