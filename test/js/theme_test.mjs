import {readFile} from "node:fs/promises"
import vm from "node:vm"
import assert from "node:assert/strict"
import {test} from "node:test"

const layout = await readFile(new URL("../../lib/redus_web/components/layouts/root.html.heex", import.meta.url), "utf8")
const script = layout.match(/<script>([\s\S]*?)<\/script>/)[1]

function page(savedTheme, systemDark = false) {
  const attributes = new Map()
  const storage = new Map(savedTheme ? [["phx:theme", savedTheme]] : [])
  const listeners = {}
  const media = {matches: systemDark, addEventListener: () => {}}
  vm.runInNewContext(script, {
    document: {documentElement: {
      hasAttribute: key => attributes.has(key),
      getAttribute: key => attributes.get(key),
      setAttribute: (key, value) => attributes.set(key, value),
    }},
    localStorage: {
      getItem: key => storage.get(key) ?? null,
      setItem: (key, value) => storage.set(key, value),
      removeItem: key => storage.delete(key),
    },
    matchMedia: () => media,
    window: {addEventListener: (name, listener) => { listeners[name] = listener }},
  })
  return {
    attributes,
    storage,
    toggle() {
      listeners["phx:set-theme"]({target: {dataset: {phxTheme: "toggle"}}})
    },
  }
}

test("the menu switches between day and night and persists the selection", () => {
  const app = page()
  assert.equal(app.attributes.get("data-theme"), "light")
  app.toggle()
  assert.equal(app.attributes.get("data-theme"), "dark")
  assert.equal(app.attributes.get("data-theme-source"), "user")
  assert.equal(app.storage.get("phx:theme"), "dark")
  assert.equal(page(app.storage.get("phx:theme")).attributes.get("data-theme"), "dark")
  app.toggle()
  assert.equal(app.attributes.get("data-theme"), "light")
  assert.equal(app.storage.get("phx:theme"), "light")
})

test("switching from the system dark theme selects and saves day mode", () => {
  const app = page(undefined, true)
  assert.equal(app.attributes.get("data-theme"), "dark")
  app.toggle()
  assert.equal(app.attributes.get("data-theme"), "light")
  assert.equal(app.storage.get("phx:theme"), "light")
  assert.equal(page(app.storage.get("phx:theme"), true).attributes.get("data-theme"), "light")
})
