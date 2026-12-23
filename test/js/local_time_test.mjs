import {readFile} from "node:fs/promises"
import vm from "node:vm"
import assert from "node:assert/strict"
import {test} from "node:test"

const source = await readFile(new URL("../../assets/js/local_time.js", import.meta.url), "utf8")
const {default: hook} = await import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)

test("mount formats using the device locale and time zone", () => {
  const el = {dateTime: "2026-12-23T15:05:00Z", textContent: "23 Dec 15:05 UTC"}
  hook.mounted.call({el})
  const expected = new Date(el.dateTime).toLocaleString(undefined, {
    dateStyle: "medium",
    timeStyle: "short",
  })
  assert.equal(el.textContent, expected)
  assert.doesNotMatch(el.textContent, /UTC$/)
})

test("local formatting respects device time zones and daylight saving on updates", () => {
  const previous = process.env.TZ
  try {
    process.env.TZ = "Europe/Madrid"
    const el = {dateTime: "2026-12-23T15:05:00Z"}
    hook.mounted.call({el})
    assert.match(el.textContent, /(?:16:05|4:05.*PM)/)

    el.dateTime = "2026-07-23T15:05:00Z"
    hook.updated.call({el})
    assert.match(el.textContent, /(?:17:05|5:05.*PM)/)

    process.env.TZ = "America/New_York"
    hook.updated.call({el})
    assert.match(el.textContent, /11:05/)
  } finally {
    if (previous === undefined) delete process.env.TZ
    else process.env.TZ = previous
  }
})

test("invalid dates and unavailable formatting preserve the fallback", () => {
  const invalid = {dateTime: "not-a-date", textContent: "Unknown date"}
  hook.mounted.call({el: invalid})
  assert.equal(invalid.textContent, "Unknown date")

  const el = {dateTime: "2026-12-23T15:05:00Z", textContent: "23 Dec 15:05 UTC"}
  const context = {
    el,
    Intl: {DateTimeFormat: class {
      constructor() { throw new Error("unavailable") }
    }},
  }
  vm.runInNewContext(source.replace("export default", "const hook =") + "\nhook.mounted.call({el})", context)
  assert.equal(el.textContent, "23 Dec 15:05 UTC")
})
