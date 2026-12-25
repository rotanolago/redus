import {readFile} from "node:fs/promises"
import assert from "node:assert/strict"
import {test} from "node:test"

const source = await readFile(new URL("../../assets/js/modal_dialog.js", import.meta.url), "utf8")
const {default: hook} = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)

function dialog(cancelEvent) {
  const listeners = new Map()
  const events = []
  const el = {
    open: false,
    dataset: {cancelEvent},
    addEventListener: (name, listener) => listeners.set(name, listener),
    removeEventListener: (name, listener) => {
      if (listeners.get(name) === listener) listeners.delete(name)
    },
    showModal() { this.open = true },
    close() { this.open = false },
  }
  const context = {el, pushEvent: (name, payload) => events.push({name, payload})}
  return {context, listeners, events}
}

test("Escape asks the server to close the appropriate modal", () => {
  for (const event of ["cancel_delete", "cancel_add_members"]) {
    const app = dialog(event)
    hook.mounted.call(app.context)
    assert.equal(app.context.el.open, true)
    let prevented = false
    app.listeners.get("cancel")({preventDefault: () => { prevented = true }})
    assert.equal(prevented, true)
    assert.deepEqual(app.events, [{name: event, payload: {}}])
    assert.equal(app.context.el.open, true)
  }
})

test("destroying a dialog closes it and removes its cancel listener", () => {
  const app = dialog("cancel_delete")
  hook.mounted.call(app.context)
  hook.destroyed.call(app.context)
  assert.equal(app.context.el.open, false)
  assert.equal(app.listeners.has("cancel"), false)
  assert.deepEqual(app.events, [])
})
