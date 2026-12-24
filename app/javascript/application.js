// First: Turbo overwrites what this entry of the history holds.
import "lib/beside_list"
import "@hotwired/turbo-rails"
import "controllers"
import { askBeforeSending } from "lib/confirm"
import { sendFormsOnce } from "lib/send_once"
import { showFlashOfFrames } from "lib/flash"
import { copyAndSelectOnClick } from "lib/clipboard"
import { keepTapsOffThePageBehind, closeOnLeaving } from "lib/popovers"
import { leavePagesOfOtherSessions } from "lib/session"

// Only links and forms inside a <turbo-frame> are Turbo's; every other page
// change is an ordinary one.
window.Turbo.config.drive.enabled = false
// Turbo would still make a visit of its own out of a link that leads out of a frame
// (target="_top"): the list then loses its place, and "back" shows old copies. On
// the window, where only links arrive that no frame has taken.
window.addEventListener("turbo:click", (event) => event.preventDefault())

leavePagesOfOtherSessions()
askBeforeSending()
sendFormsOnce()
showFlashOfFrames()
copyAndSelectOnClick()
keepTapsOffThePageBehind()
closeOnLeaving()

// "/contacts#search", the shortcut of the installed app.
if (location.hash === "#search") document.querySelector("input[type=search], input[name=q]")?.focus()
