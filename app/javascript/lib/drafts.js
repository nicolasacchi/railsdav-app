// What was typed into a form and is not saved yet, kept for this browser tab: a
// phone goes "back" without asking, and iPhones cannot ask at all.

const NAME = "draft "

const names = () => Object.keys(sessionStorage).filter((name) => name.startsWith(NAME))

export function readDraft(form) {
  return JSON.parse(sessionStorage.getItem(NAME + form) || "null")
}

export function keepDraft(form, draft) {
  try {
    sessionStorage.setItem(NAME + form, JSON.stringify(draft))
  } catch {
    // No room left: what is on the page is still there.
  }
}

export function dropDraft(form) {
  sessionStorage.removeItem(NAME + form)
}

export function forgetDrafts() {
  names().forEach((name) => sessionStorage.removeItem(name))
}

// A form that was sent and is not on the page that answered has been saved. When
// there was no answer, or a refusal, its draft is still needed.
export function forgetSavedDrafts() {
  if (document.querySelector("[data-controller~=contact-form], .toast--alert")) return

  for (const name of names()) {
    if (JSON.parse(sessionStorage.getItem(name)).sent) sessionStorage.removeItem(name)
  }
}
