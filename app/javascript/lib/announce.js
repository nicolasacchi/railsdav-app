// Says something to screen readers without showing it.
export function announce(text) {
  const region = document.getElementById("announcer")
  region.textContent = ""
  // Emptied first, or the same text twice in a row would be no change.
  setTimeout(() => { region.textContent = text }, 150)
}
