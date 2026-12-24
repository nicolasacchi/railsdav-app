import { Controller } from "@hotwired/stimulus"

const LONGEST_SIDE = 640
const MAX_BYTES = 150 * 1024
const QUALITIES = [0.85, 0.75, 0.6, 0.45, 0.3]

// Shows the picture chosen for a contact and makes it small enough for the card
// before it is sent. Without JavaScript the file is sent as it is.
export default class extends Controller {
  static targets = ["file", "data", "preview", "remove", "removeRow", "error"]

  connect() {
    this.stored ??= this.previewTarget.dataset.stored || ""
  }

  async choose() {
    const file = this.fileTarget.files[0]
    this.errorTarget.hidden = true
    this.dataTarget.value = ""
    // Until the small picture is ready, saving sends the file.
    this.fileTarget.name = "photo"
    if (!file) return this.show(this.removeTarget.checked ? "" : this.stored)

    const picture = await this.shrink(file).catch(() => null)
    // Another file was chosen meanwhile.
    if (file !== this.fileTarget.files[0]) return
    if (!picture) return this.refuse()

    this.dataTarget.value = picture
    this.fileTarget.removeAttribute("name")
    this.removeTarget.checked = false
    this.show(picture)
    // The form keeps a draft of what was changed, and this comes a moment later.
    this.element.dispatchEvent(new Event("change", { bubbles: true }))
  }

  // The form has put back what was chosen on an earlier visit.
  restored() {
    if (this.dataTarget.value) this.fileTarget.removeAttribute("name")
    this.show(this.dataTarget.value || (this.removeTarget.checked ? "" : this.stored))
  }

  // Also puts the stored picture back.
  toggleRemoval() {
    this.fileTarget.value = ""
    this.dataTarget.value = ""
    this.errorTarget.hidden = true
    this.show(this.removeTarget.checked ? "" : this.stored)
  }

  // The orientation a phone notes next to the picture is applied, and the notes,
  // which can include the place, are left behind.
  async shrink(file) {
    const image = await createImageBitmap(file, { imageOrientation: "from-image" })
    const scale = Math.min(1, LONGEST_SIDE / Math.max(image.width, image.height))
    const canvas = document.createElement("canvas")
    canvas.width = Math.max(1, Math.round(image.width * scale))
    canvas.height = Math.max(1, Math.round(image.height * scale))

    const context = canvas.getContext("2d")
    context.imageSmoothingQuality = "high"
    // JPEG has no transparency: without this it turns black.
    context.fillStyle = "white"
    context.fillRect(0, 0, canvas.width, canvas.height)
    context.drawImage(image, 0, 0, canvas.width, canvas.height)
    image.close()

    let picture
    for (const quality of QUALITIES) {
      picture = canvas.toDataURL("image/jpeg", quality)
      if (picture.length * 0.75 <= MAX_BYTES) break
    }
    return picture
  }

  refuse() {
    this.fileTarget.value = ""
    this.errorTarget.hidden = false
    this.show(this.removeTarget.checked ? "" : this.stored)
  }

  show(source) {
    if (source) {
      this.previewTarget.src = source
    } else {
      this.previewTarget.removeAttribute("src")
    }
    this.previewTarget.hidden = !source
    this.removeRowTarget.hidden = !(source || this.stored)
    // Nothing left to put back.
    if (this.removeRowTarget.hidden) this.removeTarget.checked = false
  }
}
