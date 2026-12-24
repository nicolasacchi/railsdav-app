// A contact beside the list has the address of its own page, and that is what a
// reload asks for, or the way back from another page. Where there is room for both
// it goes back to the list, which opens the contact again (#openAddress in
// contact_list_controller.js). A contact opened by its address stays alone.

export const DESKTOP = "(min-width: 1024px)"
const PLACE = "contact-list-place"

// The path of a contact's page, or null. Part of the address can come from a
// crafted link, so nothing else may be loaded into the panel or navigated to.
export function contactPath(href) {
  if (!href) return null
  try {
    const url = new URL(href, location.origin)
    const contact = url.origin === location.origin && /^\/addressbooks\/[^/]+\/contacts\/[^/]+/.test(url.pathname)
    return contact ? url.pathname + url.search : null
  } catch {
    return null
  }
}

// What the list wrote into this entry of the history: its address and the place of
// the entry among the others.
const { list, place } = history.state ?? {}
const path = contactPath(location.href)
if (list && path && matchMedia(DESKTOP).matches) {
  sessionStorage.setItem(PLACE, place)
  location.replace(`${list}#${path}`)
}

// Turbo has overwritten the entry by the time the list asks, and the list that a
// contact goes back to has an entry without a word in it.
export function placeInHistory() {
  const handedOver = Number(sessionStorage.getItem(PLACE))
  sessionStorage.removeItem(PLACE)
  return place ?? handedOver
}
