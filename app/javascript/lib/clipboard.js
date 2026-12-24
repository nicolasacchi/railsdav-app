import { announce } from "lib/announce"
import { say } from "lib/flash"

async function copy(button) {
  await navigator.clipboard.writeText(button.dataset.copy)
  if (button.classList.contains("is-copied")) return

  const { copied } = document.getElementById("announcer").dataset
  // A button with words changes them. One with a picture only changes that
  // (.copy-btn in 30_components.css), under the finger that has just pressed it: so
  // it is said below as well.
  const words = button.textContent.trim() ? [...button.childNodes] : null
  if (words) {
    button.replaceChildren(copied)
    announce(copied)
  } else {
    say(copied)
  }
  button.classList.add("is-copied")
  setTimeout(() => {
    if (words) button.replaceChildren(...words)
    button.classList.remove("is-copied")
  }, 1500)
}

export function copyAndSelectOnClick() {
  document.addEventListener("click", (event) => {
    const button = event.target.closest("[data-copy]")
    if (button) return copy(button)

    if (event.target.matches("[data-select-on-click]")) event.target.select()
  })
}
