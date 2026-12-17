import { Controller } from "@hotwired/stimulus"

const POLL_MS = 5000
const ANNOUNCE_MS = 60000
const LIST_STATE_MS = 30000
// Signed out, or the import is gone: asking again changes nothing.
const FINAL_STATUSES = [401, 404]

// Connects to data-controller="books--goodreads-import-progress".
//
// Keeps the page of a running Goodreads import up to date: asks for the numbers
// every few seconds while the tab is visible and writes them into the page, so
// nothing jumps and the email box is left alone. The book covers are replaced
// only when there are new ones, and not while one of them has the focus. Once the import is over the page is loaded
// again, and the server answers with the summary. Without JavaScript the page
// still shows how far the import was when it was loaded.
export default class extends Controller {
  static values = { url: String, booksKey: String }
  static targets = ["count", "percent", "bar", "note", "section", "books", "status", "emailError"]

  connect() {
    this.stopped = false
    this.abortController = null
    this.announcedAt = Date.now()
    this.listStateAt = 0
    this.listStateStale = false
    this.onVisible = () => { if (!document.hidden) this.poll() }
    document.addEventListener("visibilitychange", this.onVisible)
    this.timer = setInterval(() => this.poll(), POLL_MS)
  }

  disconnect() {
    this.stop()
    this.abortController?.abort()
  }

  stop() {
    this.stopped = true
    clearInterval(this.timer)
    document.removeEventListener("visibilitychange", this.onVisible)
  }

  async poll() {
    if (this.stopped || document.hidden || this.abortController) return

    this.abortController = new AbortController()
    try {
      const url = new URL(this.urlValue, window.location.origin)
      url.searchParams.set("books_key", this.booksKeyValue)
      const response = await fetch(url, {
        credentials: "same-origin",
        headers: { Accept: "application/json" },
        signal: this.abortController.signal
      })
      if (FINAL_STATUSES.includes(response.status) || response.redirected) return this.stop()
      if (!response.ok) return

      const data = await response.json()
      if (this.stopped) return
      if (data.finished) {
        this.stop()
        window.Turbo.visit(window.location.href, { action: "replace" })
        return
      }
      this.show(data)
    } catch {
      // Aborted by disconnect(), or the network was away: the next turn asks again.
    } finally {
      this.abortController = null
    }
  }

  show({ done, total, percent, note, books_key: key, books_html: html }) {
    const count = `${done.toLocaleString("en-US")} of ${total.toLocaleString("en-US")} books`
    this.countTarget.textContent = count
    this.percentTarget.textContent = `${percent}%`
    this.barTarget.value = percent
    this.noteTarget.textContent = note
    if (html && !this.booksTarget.contains(document.activeElement)) {
      this.booksTarget.innerHTML = html
      this.sectionTarget.hidden = key === ""
      this.booksKeyValue = key
      this.listStateStale = true
    }
    this.refreshListState()
    // A screen reader hears the count now and then, not every five seconds.
    if (Date.now() - this.announcedAt >= ANNOUNCE_MS) {
      this.announcedAt = Date.now()
      this.statusTarget.textContent = count
    }
  }

  // The cards show which lists their book is on from this browser's copy of the
  // member's lists, which the import's job could not update. The whole copy is
  // sent again, so at most every half minute while new covers keep coming.
  refreshListState() {
    if (!this.listStateStale || Date.now() - this.listStateAt < LIST_STATE_MS) return

    this.listStateStale = false
    this.listStateAt = Date.now()
    window.Stimulus?.getControllerForElementAndIdentifier?.(document.body, "user-list-state")?.refresh({ conditional: true })
  }

  async saveEmail(event) {
    const box = event.target
    const wanted = box.checked
    this.emailErrorTarget.hidden = true
    try {
      const response = await fetch(box.dataset.saveUrl, {
        method: "PATCH",
        credentials: "same-origin",
        headers: {
          Accept: "application/json",
          "Content-Type": "application/json",
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || ""
        },
        body: JSON.stringify({ email_when_done: wanted })
      })
      if (response.ok) return
    } catch {
      // Shown below, like any other failure.
    }
    box.checked = !wanted
    this.emailErrorTarget.hidden = false
  }
}
