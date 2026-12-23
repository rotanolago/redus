function renderLocalTime(element) {
  const date = new Date(element.dateTime)
  if (!Number.isFinite(date.getTime())) return

  try {
    element.textContent = new Intl.DateTimeFormat(undefined, {
      dateStyle: "medium",
      timeStyle: "short",
    }).format(date)
  } catch {
    // Keep the labelled UTC fallback if local formatting is unavailable.
  }
}

export default {
  mounted() { renderLocalTime(this.el) },
  updated() { renderLocalTime(this.el) },
}
