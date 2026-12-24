// "Back" shows pages from the browser's memory, without asking the server: also
// after somebody has signed out, or somebody else has signed in. Every page names
// the session it was made for, and a cookie names the present one
// (RailsdavAuthentication#mark_session).
import { forgetDrafts, forgetSavedDrafts } from "lib/drafts"

const ofPage = document.querySelector("meta[name=session-mark]")?.content || null
// What the cookie says after somebody has signed out.
const SIGNED_OUT = "out"

function cookie() {
  return document.cookie.match(/(?:^|; )_railsdav_app_mark=([^;]+)/)?.[1] || null
}

function leaveFor(address) {
  document.documentElement.hidden = true
  location.replace(address)
}

function compare() {
  const now = cookie()
  if (now === SIGNED_OUT) {
    forgetDrafts()
    if (ofPage) leaveFor("/login")
  } else if (ofPage) {
    // Without a cookie the browser was closed meanwhile. The server knows whether the
    // user stays signed in, and shows the same page again.
    if (now !== ofPage) leaveFor(location.pathname + location.search)
  } else if (now && (location.pathname === "/" || document.querySelector("input[type=password]"))) {
    // Signed in since: the page that asks for it, maybe with the password still in it.
    leaveFor("/")
  }
}

export function leavePagesOfOtherSessions() {
  // A page that has just come from the server is right.
  if (performance.getEntriesByType("navigation")[0]?.type === "back_forward") compare()
  addEventListener("pageshow", (event) => { if (event.persisted) compare() })

  if (ofPage) forgetSavedDrafts()
  else if (cookie() === SIGNED_OUT) forgetDrafts()
}
