import {readFile} from "node:fs/promises"
import vm from "node:vm"
import assert from "node:assert/strict"
import {test} from "node:test"

const source = await readFile(new URL("../../priv/static/sw.js", import.meta.url), "utf8")

function worker(navigator = {}) {
  const listeners = {}
  const notifications = []
  vm.runInNewContext(source, {
    navigator,
    self: {
      addEventListener: (name, listener) => { listeners[name] = listener },
      registration: {showNotification: async (title, options) => {
        notifications.push({title, options})
      }},
    },
  })
  return {
    notifications,
    async dispatch(name, data) {
      let done
      listeners[name]({data, waitUntil: promise => { done = promise }})
      await done
    },
  }
}

test("push sets the unread count without revealing message content", async () => {
  const counts = []
  const sw = worker({setAppBadge: async count => counts.push(count)})
  await sw.dispatch("push", {json: () => ({count: 7})})
  assert.deepEqual(counts, [7])
  assert.equal(sw.notifications.length, 1)
  assert.equal(sw.notifications[0].options.body, "You have new messages.")
})

test("reading updates the count and clears the badge at zero", async () => {
  const counts = []
  let cleared = 0
  const sw = worker({
    setAppBadge: async count => counts.push(count),
    clearAppBadge: async () => { cleared++ },
  })
  await sw.dispatch("message", {type: "redus:badge", count: 2})
  await sw.dispatch("message", {type: "redus:badge", count: 0})
  await sw.dispatch("message", {type: "redus:badge", count: -1})
  assert.deepEqual(counts, [2])
  assert.equal(cleared, 1)
  assert.equal(sw.notifications.length, 0)
})

test("zero falls back to setAppBadge when clearAppBadge is unavailable", async () => {
  const counts = []
  const sw = worker({setAppBadge: async count => counts.push(count)})
  await sw.dispatch("message", {type: "redus:badge", count: 0})
  assert.deepEqual(counts, [0])
})

test("unsupported or rejected badging and older pushes still show notifications", async () => {
  for (const navigator of [{}, {setAppBadge: async () => { throw new Error("denied") }}]) {
    const sw = worker(navigator)
    await sw.dispatch("push", null)
    await sw.dispatch("push", {json: () => { throw new Error("invalid payload") }})
    assert.equal(sw.notifications.length, 2)
  }
})
