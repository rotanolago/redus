export default {
  mounted() {
    this.onCancel = event => {
      event.preventDefault()
      this.pushEvent(this.el.dataset.cancelEvent, {})
    }
    this.el.addEventListener("cancel", this.onCancel)
    this.el.showModal()
  },
  destroyed() {
    this.el.removeEventListener("cancel", this.onCancel)
    if (this.el.open) this.el.close()
  },
}
