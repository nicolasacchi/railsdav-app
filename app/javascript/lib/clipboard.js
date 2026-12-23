import { announce } from "lib/announce"

async function copy(button) {
  await navigator.clipboard.writeText(button.dataset.copy)
  if (button.classList.contains("is-copied")) return

  const { copied } = document.getElementById("announcer").dataset
  // An icon button changes its picture (.copy-btn in 30_components.css), one
  // with words its words.
  const words = button.textContent.trim() ? button.textContent : null
  if (words) button.textContent = copied
  button.classList.add("is-copied")
  announce(copied)
  setTimeout(() => {
    if (words) button.textContent = words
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
