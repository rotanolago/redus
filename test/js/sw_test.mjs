import {readFile} from "node:fs/promises"
import vm from "node:vm"
import assert from "node:assert/strict"
import {test} from "node:test"

const source = await readFile(new URL("../../priv/static/sw.js", import.meta.url), "utf8")

function worker(navigator = {}, clients = {}) {
  const listeners = {}
  const notifications = []
  vm.runInNewContext(source, {
    navigator,
    URL,
    self: {
      location: {origin: "https://redus.test"},
      clients,
      addEventListener: (name, listener) => { listeners[name] = listener },
      registration: {showNotification: async (title, options) => {
        notifications.push({title, options})
      }},
    },
  })
  return {
    notifications,
    async dispatch(name, data, details = {}) {
      let done
      listeners[name]({data, ...details, waitUntil: promise => { done = promise }})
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

test("notification clicks focus the chat without navigating an admin window", async () => {
  const actions = []
  let closed = false
  const sw = worker({}, {
    matchAll: async () => {
      assert.equal(closed, true)
      return [
        {url: "https://redus.test/f/rivera/admin", navigate: () => assert.fail("Admin navigated")},
        {url: "https://redus.test/f/rivera/chat/1", navigate: async url => {
          actions.push(["navigate", url])
          return {focus: () => actions.push(["focus"])}
        }},
      ]
    },
    openWindow: () => assert.fail("An existing chat should be reused"),
  })
  await sw.dispatch("notificationclick", null, {notification: {close: () => { closed = true }}})
  assert.deepEqual(actions, [["navigate", "https://redus.test/"], ["focus"]])
})

test("notification clicks open the inbox when no usable chat window remains", async () => {
  const admin = {url: "https://redus.test/f/rivera/admin", navigate: () => assert.fail("Admin navigated")}
  const closingChat = {
    url: "https://redus.test/f/rivera/chat/1",
    navigate: async () => { throw new Error("Window closed") },
  }
  for (const windows of [[admin], [admin, closingChat]]) {
    const opened = []
    const sw = worker({}, {
      matchAll: async () => windows,
      openWindow: url => opened.push(url),
    })
    await sw.dispatch("notificationclick", null, {notification: {close: () => {}}})
    assert.deepEqual(opened, ["https://redus.test/"])
  }
})
