// Passes on what the page prints and what goes wrong in it.
(() => {
  const handler = webkit.messageHandlers.whirConsole
  const post = handler.postMessage.bind(handler)
  const show = value => {
    if (typeof value === "string") return value
    if (value instanceof Error) return value.stack ? `${value}\n${value.stack}` : String(value)
    try { return JSON.stringify(value) ?? String(value) } catch { return String(value) }
  }
  const send = (level, text) => { try { post({ level, text: String(text).slice(0, 4000) }) } catch {} }
  for (const level of ["log", "info", "warn", "error", "debug"]) {
    const original = console[level]
    console[level] = function (...values) {
      send(level, values.map(show).join(" "))
      return original.apply(this, values)
    }
  }
  addEventListener("error", event => {
    if (event.message) send("error", `${event.message} (${event.filename}:${event.lineno})`)
    else if (event.target?.src || event.target?.href) send("error", `could not load ${event.target.src || event.target.href}`)
  }, true)
  addEventListener("unhandledrejection", event => send("error", `unhandled rejection: ${show(event.reason)}`))
})()
