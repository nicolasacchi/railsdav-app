// A tap beside an open sheet or menu closes it, and the browser passes the same tap
// on to whatever lies there: a contact opens, a number is called. Where the page
// behind is shaded nobody means to press anything on it.

function shades(popover) {
  return !["transparent", "rgba(0, 0, 0, 0)"].includes(getComputedStyle(popover, "::backdrop").backgroundColor)
}

export function keepTapsOffThePageBehind() {
  let closing = false

  addEventListener("pointerdown", (event) => {
    const open = [...document.querySelectorAll(":popover-open")]
    const opener = event.target.closest("[popovertarget]")?.getAttribute("popovertarget")
    closing = open.some(shades) && !open.some((popover) => popover.contains(event.target) || popover.id === opener)
    if (closing) event.stopPropagation()
  }, { capture: true })

  addEventListener("click", (event) => {
    // Without a count it is the Enter key.
    if (!closing || event.detail === 0) return

    closing = false
    event.preventDefault()
    event.stopImmediatePropagation()
  }, { capture: true })
}

// "Back" shows the page as it was left: with the sheet the link was in.
export function closeOnLeaving() {
  addEventListener("pagehide", () => {
    document.querySelectorAll(":popover-open").forEach((popover) => popover.hidePopover())
    document.querySelectorAll("dialog[open]").forEach((dialog) => dialog.close())
  })
}
