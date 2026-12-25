function standalone() {
  return navigator.standalone || matchMedia("(display-mode: standalone)").matches
}

function isIOS() {
  return /iPad|iPhone|iPod/.test(navigator.userAgent) ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)
}

function installControls() {
  const control = document.querySelector("#pwa-install")
  if (!control || standalone()) return

  const button = control.querySelector("[data-pwa-install-button]")
  const help = control.querySelector("[data-pwa-install-help]")
  control.querySelector(isIOS() ? "[data-pwa-ios]" : "[data-pwa-other]").hidden = false
  control.hidden = false
  let prompt

  window.addEventListener("beforeinstallprompt", event => {
    event.preventDefault()
    prompt = event
    button.hidden = false
    help.hidden = true
  })

  button.addEventListener("click", async () => {
    if (!prompt) return
    const event = prompt
    prompt = null
    button.hidden = true

    try {
      await event.prompt()
      const {outcome} = await event.userChoice
      if (outcome === "accepted") control.hidden = true
    } catch {
      // The browser can withdraw the prompt between the event and the click.
    } finally {
      help.hidden = false
    }
  })

  window.addEventListener("appinstalled", () => { control.hidden = true })
}

function decodeKey(value) {
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/")
  return Uint8Array.from(atob(base64.padEnd(Math.ceil(base64.length / 4) * 4, "=")), c => c.charCodeAt(0))
}

async function notifications(panel, registration, csrfToken) {
  const status = panel.querySelector("[data-push-status]")
  const button = panel.querySelector("[data-push-toggle]")
  if (isIOS() && !standalone()) {
    status.textContent = "Install Redus on your Home Screen and open it to enable notifications."
    return
  }
  if (!registration.pushManager || !("Notification" in window)) {
    status.textContent = "Push notifications are not supported here."
    return
  }
  if (!panel.dataset.vapidKey) {
    status.textContent = "Push notifications are not configured on this server."
    return
  }

  let subscription
  let enabled = false
  let sequence = 0
  const tab = crypto.randomUUID()
  const key = decodeKey(panel.dataset.vapidKey)
  const keyChanged = sub => {
    const currentKey = sub?.options.applicationServerKey
    return currentKey && new Uint8Array(currentKey).toString() !== key.toString()
  }

  async function post(action, payload = {}, keepalive = false) {
    const response = await fetch(panel.dataset.pushUrl, {
      method: "POST",
      credentials: "same-origin",
      headers: {"Content-Type": "application/json", "Accept": "application/json", "X-CSRF-Token": csrfToken},
      body: JSON.stringify({action, ...payload}),
      keepalive,
    })
    if (!response.ok) throw new Error("Push settings request failed")
    return response.status === 204 ? null : response.json()
  }

  function presence(visible = document.visibilityState === "visible") {
    if (enabled && subscription) {
      void post("presence", {endpoint: subscription.endpoint, tab, sequence: ++sequence, visible}, true)
        .catch(() => {})
    }
  }

  function render() {
    button.hidden = false
    button.textContent = enabled ? "Disable notifications" : "Enable notifications"
    status.textContent = ""
  }

  async function enableNotifications() {
    const permission = await Notification.requestPermission()
    if (permission !== "granted") {
      status.textContent = "Notifications are off. You can change permission in your browser settings."
      return false
    }

    subscription = await registration.pushManager.getSubscription()
    if (keyChanged(subscription)) {
      await subscription.unsubscribe()
      subscription = null
    }
    subscription ||= await registration.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: key})
    await post("enable", {subscription: subscription.toJSON()})
    enabled = true
    presence()
    return true
  }

  async function disableNotifications() {
    await post("disable")
    enabled = false
    await subscription?.unsubscribe().catch(() => {})
    subscription = null
  }

  button.addEventListener("click", async () => {
    button.disabled = true
    try {
      if (enabled) {
        await disableNotifications()
      } else if (!await enableNotifications()) {
        return
      }
      render()
    } catch {
      status.textContent = "Could not update notifications. Try again."
    } finally {
      button.disabled = false
    }
  })

  subscription = await registration.pushManager.getSubscription()
  if (subscription && Notification.permission === "granted" && !keyChanged(subscription)) {
    enabled = (await post("status", {endpoint: subscription.endpoint})).enabled
  }
  render()
  presence()
  document.addEventListener("visibilitychange", () => presence())
  window.addEventListener("pagehide", () => presence(false))
  window.addEventListener("pageshow", () => presence())
  window.setInterval(() => {
    if (document.visibilityState === "visible") presence(true)
  }, 25_000)
}

function setupBadgeUpdates() {
  window.addEventListener("phx:app-badge", event => {
    const count = event.detail?.count
    if (!Number.isSafeInteger(count) || count < 0) return
    void navigator.serviceWorker.ready.then(registration => {
      registration.active?.postMessage({type: "redus:badge", count})
    }).catch(() => {})
  })
}

function setupUnavailableAlert() {
  const unavailable = document.querySelector("[data-push-unavailable]")
  const dismissalKey = "redus:notifications-unavailable-dismissed"
  let dismissed = false
  try {
    dismissed = window.sessionStorage.getItem(dismissalKey) === "true"
  } catch {
    // Storage can be unavailable in private browsing.
  }
  unavailable?.querySelector("[data-push-unavailable-close]").addEventListener("click", () => {
    unavailable.hidden = true
    dismissed = true
    try {
      window.sessionStorage.setItem(dismissalKey, "true")
    } catch {
      // Keep the alert dismissed for the current page.
    }
  })

  return () => {
    if (unavailable && !dismissed) unavailable.hidden = false
  }
}

export function setupPWA(csrfToken) {
  if (!window.isSecureContext || !("serviceWorker" in navigator)) return

  setupBadgeUpdates()
  installControls()
  const panel = document.querySelector("#pwa-notifications")
  const showUnavailableAlert = setupUnavailableAlert()

  navigator.serviceWorker.register("/sw.js", {scope: "/", updateViaCache: "none"})
    .then(async () => {
      if (!panel) return
      const registration = await navigator.serviceWorker.ready
      await notifications(panel, registration, csrfToken)
    })
    .catch(showUnavailableAlert)
}
