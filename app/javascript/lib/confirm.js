// The question before a form with data-turbo-confirm (on the form or on the
// pressed button) is sent. Inside a <turbo-frame> Turbo asks for it; everywhere
// else the listener at the end does.

const DANGER = ["btn--danger", "menu__item--danger"]

// The words that can be seen: what is there for screen readers only would fill the
// dialog with a sentence.
function labelOf(button) {
  if (!button) return ""

  const seen = button.cloneNode(true)
  seen.querySelectorAll(".visually-hidden").forEach((hidden) => hidden.remove())
  return button.dataset.confirmLabel || seen.textContent.trim() || button.ariaLabel || button.value
}

let answer = null
// Those the dialog came with.
let words = null

function ask(message, form, submitter) {
  // A question that was left open must not take the answer to this one.
  answer?.(false)

  const dialog = document.getElementById("confirm")
  const [cancel, confirm] = dialog.querySelectorAll("button")
  const button = submitter || form.querySelector("button:not([type=button]), input[type=submit]")
  const danger = DANGER.some((name) => button?.classList.contains(name))

  dialog.querySelector("#confirm-message").textContent = message
  words ??= { stay: cancel.textContent, go: confirm.textContent }
  cancel.textContent = button?.dataset.confirmStay || words.stay
  confirm.textContent = labelOf(button) || words.go
  confirm.className = `btn ${danger ? "btn--danger" : "btn--primary"}`
  dialog.returnValue = ""
  dialog.showModal()
  // Enter must not delete anything by accident.
  const first = danger ? cancel : confirm
  first.focus()

  return new Promise((resolve) => { answer = resolve })
}

function listenToDialog() {
  const dialog = document.getElementById("confirm")
  dialog.addEventListener("close", () => {
    // Browsers report the closing a moment later; by then the next question may
    // be on the screen.
    if (!dialog.open) answer?.(dialog.returnValue === "confirm")
  })
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) dialog.close()
  })
}

export function askBeforeSending() {
  listenToDialog()
  window.Turbo.config.forms.confirm = ask
  let confirmed = null

  // On the window, after everybody else: a submission that Turbo has taken over
  // never gets here, one that a script has stopped needs no question.
  window.addEventListener("submit", async (event) => {
    const { target: form, submitter } = event
    if (event.defaultPrevented || form === confirmed) return

    const message = submitter?.dataset.turboConfirm || form.dataset.turboConfirm
    if (!message) return

    event.preventDefault()
    if (!await ask(message, form, submitter)) return

    confirmed = form
    form.requestSubmit(submitter)
    confirmed = null
  })
}
