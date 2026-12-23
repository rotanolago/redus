function validTargets(targets) {
  if (!Array.isArray(targets) || targets.length === 0) return false

  return targets.every(target =>
    target !== null &&
    typeof target === "object" &&
    !Array.isArray(target) &&
    Object.keys(target).length === 2 &&
    Number.isSafeInteger(target.conversation_id) &&
    target.conversation_id > 0 &&
    Number.isSafeInteger(target.message_id) &&
    target.message_id > 0
  )
}

export default {
  mounted() {
    this.deliveryTargetsRef = this.handleEvent("delivery-targets", payload => {
      const targets = payload && typeof payload === "object" ? payload.targets : null
      if (validTargets(targets)) this.pushEvent("mark_delivered", {targets})
    })
  },
  reconnected() {
    this.pushEvent("delivery_sync", {})
  },
  destroyed() {
    if (this.deliveryTargetsRef !== undefined) {
      this.removeHandleEvent(this.deliveryTargetsRef)
    }
  },
}
