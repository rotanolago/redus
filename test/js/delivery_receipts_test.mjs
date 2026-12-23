import {readFile} from "node:fs/promises"
import assert from "node:assert/strict"
import {test} from "node:test"

const source = await readFile(new URL("../../assets/js/delivery_receipts.js", import.meta.url), "utf8")
const {default: hook} = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)

function mountedHook() {
  const events = {}
  const pushed = []
  const removed = []
  const context = {
    handleEvent: (name, callback) => {
      events[name] = callback
      return name
    },
    pushEvent: (...args) => pushed.push(args),
    removeHandleEvent: ref => removed.push(ref),
  }
  hook.mounted.call(context)
  return {context, events, pushed, removed}
}

test("mount acknowledges received delivery targets without a visibility gate", () => {
  const {events, pushed} = mountedHook()
  globalThis.document = {visibilityState: "hidden"}
  const targets = [{conversation_id: 12, message_id: 34}]

  events["delivery-targets"]({targets})

  assert.deepEqual(pushed, [["mark_delivered", {targets}]])
})

test("empty or malformed delivery target payloads are ignored", () => {
  const {events, pushed} = mountedHook()

  for (const payload of [
    null,
    {},
    {targets: []},
    {targets: "not-an-array"},
    {targets: [null]},
    {targets: [{conversation_id: 12}]},
    {targets: [{conversation_id: "12", message_id: 34}]},
    {targets: [{conversation_id: 12, message_id: 34, unexpected: true}]},
  ]) {
    events["delivery-targets"](payload)
  }

  assert.deepEqual(pushed, [])
})

test("reconnection requests a fresh server sync and destroy removes the handler", () => {
  const {context, pushed, removed} = mountedHook()

  hook.reconnected.call(context)
  hook.destroyed.call(context)

  assert.deepEqual(pushed, [["delivery_sync", {}]])
  assert.deepEqual(removed, ["delivery-targets"])
})
