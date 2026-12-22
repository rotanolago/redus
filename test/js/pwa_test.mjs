import {readFile} from "node:fs/promises"
import assert from "node:assert/strict"
import {test} from "node:test"

const source = await readFile(new URL("../../assets/js/pwa.js", import.meta.url), "utf8")
const {setupPWA} = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)

async function failedRegistration(storage) {
  let dismiss
  let registrations = 0
  const close = {addEventListener: (_, listener) => { dismiss = listener }}
  const banner = {hidden: true, querySelector: () => close}
  const panel = {querySelector: () => banner}

  globalThis.window = {isSecureContext: true, sessionStorage: storage}
  globalThis.document = {querySelector: selector => selector === "#pwa-notifications" ? panel : null}
  Object.defineProperty(globalThis, "navigator", {
    configurable: true,
    value: {serviceWorker: {register: () => {
      registrations++
      return Promise.reject(new Error("unavailable"))
    }}},
  })

  setupPWA("token")
  await new Promise(resolve => setImmediate(resolve))
  return {banner, dismiss, registrations}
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
