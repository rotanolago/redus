import {readFile} from "node:fs/promises"
import assert from "node:assert/strict"
import {test} from "node:test"

const source = await readFile(new URL("../../assets/js/pwa.js", import.meta.url), "utf8")
const {setupPWA} = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)

async function failedRegistration(storage) {
  let dismiss
  let registrations = 0
  const listeners = {}
  const messages = []
  const close = {addEventListener: (_, listener) => { dismiss = listener }}
  const banner = {hidden: true, querySelector: () => close}
  const panel = {querySelector: () => banner}

  globalThis.window = {
    isSecureContext: true,
    sessionStorage: storage,
    addEventListener: (name, listener) => { listeners[name] = listener },
  }
  globalThis.document = {querySelector: selector => {
    if (selector === "#pwa-notifications") return panel
    if (selector === "[data-push-unavailable]") return banner
    return null
  }}
  Object.defineProperty(globalThis, "navigator", {
    configurable: true,
    value: {serviceWorker: {
      ready: Promise.resolve({active: {postMessage: message => messages.push(message)}}),
      register: () => {
      registrations++
      return Promise.reject(new Error("unavailable"))
    }}},
  })

  setupPWA("token")
  await new Promise(resolve => setImmediate(resolve))
  return {banner, dismiss, registrations, listeners, messages}
}

function session() {
  const values = new Map()
  return {
    getItem: key => values.get(key) ?? null,
    setItem: (key, value) => values.set(key, value),
  }
}

test("dismissal lasts for the session without preventing registration", async () => {
  const storage = session()
  const first = await failedRegistration(storage)
  assert.equal(first.banner.hidden, false)
  first.dismiss()
  assert.equal(first.banner.hidden, true)

  const reload = await failedRegistration(storage)
  assert.equal(reload.banner.hidden, true)
  assert.equal(reload.registrations, 1)

  const freshSession = await failedRegistration(session())
  assert.equal(freshSession.banner.hidden, false)
})

test("the banner can still be dismissed when session storage is unavailable", async () => {
  const storage = {
    getItem: () => { throw new Error("storage denied") },
    setItem: () => { throw new Error("storage denied") },
  }
  const page = await failedRegistration(storage)
  assert.equal(page.banner.hidden, false)
  page.dismiss()
  assert.equal(page.banner.hidden, true)
})

test("unread updates reach the worker, including zero after reading", async () => {
  const page = await failedRegistration(session())
  for (const count of [3, 0, -1, "2", 1.5]) {
    page.listeners["phx:app-badge"]({detail: {count}})
  }
  await new Promise(resolve => setImmediate(resolve))
  assert.deepEqual(page.messages, [
    {type: "redus:badge", count: 3},
    {type: "redus:badge", count: 0},
  ])
})

async function notificationsPage({enabled = false, permission = "granted"} = {}) {
  let toggle
  let unsubscribed = false
  const requests = []
  const status = {textContent: "Previous status"}
  const button = {
    hidden: true,
    addEventListener: (_, listener) => { toggle = listener },
  }
  const panel = {
    dataset: {vapidKey: "AA", pushUrl: "/f/rivera/push"},
    querySelector: selector => selector === "[data-push-toggle]" ? button : status,
  }
  const subscription = {
    endpoint: "https://example.test/push",
    options: {},
    unsubscribe: async () => { unsubscribed = true },
    toJSON: () => ({endpoint: "https://example.test/push"}),
  }
  const registration = {pushManager: {
    getSubscription: async () => enabled ? subscription : null,
    subscribe: async () => subscription,
  }}
  globalThis.window = {
    isSecureContext: true,
    Notification: {permission, requestPermission: async () => permission},
    sessionStorage: session(),
    addEventListener: () => {},
    setInterval: () => {},
  }
  globalThis.Notification = window.Notification
  globalThis.document = {
    visibilityState: "visible",
    querySelector: selector => selector === "#pwa-notifications" ? panel : null,
    addEventListener: () => {},
  }
  Object.defineProperty(globalThis, "navigator", {
    configurable: true,
    value: {
      userAgent: "Chrome",
      serviceWorker: {
        register: async () => registration,
        ready: Promise.resolve(registration),
      },
    },
  })
  globalThis.fetch = async (_, options) => {
    requests.push(options)
    return {
      ok: true,
      status: JSON.parse(options.body).action === "status" ? 200 : 204,
      json: async () => ({enabled}),
    }
  }

  setupPWA("token")
  await new Promise(resolve => setImmediate(resolve))
  return {button, status, requests, toggle, isUnsubscribed: () => unsubscribed}
}

test("enabled notifications show only the disable button and can be disabled", async () => {
  const page = await notificationsPage({enabled: true})
  assert.equal(page.button.hidden, false)
  assert.equal(page.button.textContent, "Disable notifications")
  assert.equal(page.status.textContent, "")

  await page.toggle()
  assert.equal(page.isUnsubscribed(), true)
  assert.equal(page.button.textContent, "Enable notifications")
  assert.equal(page.status.textContent, "")
})

test("enabling notifications registers before announcing presence", async () => {
  const page = await notificationsPage()
  await page.toggle()
  assert.deepEqual(page.requests.map(request => JSON.parse(request.body).action), ["enable", "presence"])
  assert.equal(page.requests[0].credentials, "same-origin")
  assert.equal(page.requests[0].headers["X-CSRF-Token"], "token")
  assert.equal(page.button.textContent, "Disable notifications")
  assert.equal(page.button.disabled, false)
})

test("denied permission leaves notifications disabled without registering", async () => {
  const page = await notificationsPage({permission: "denied"})
  await page.toggle()
  assert.deepEqual(page.requests, [])
  assert.equal(page.button.textContent, "Enable notifications")
  assert.equal(page.button.disabled, false)
  assert.match(page.status.textContent, /Notifications are off/)
})
