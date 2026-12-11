import { Controller } from "@hotwired/stimulus"
import { onAllowed } from "./ads/runtime"

// Reveals the grid ad row and fills it, but only once this visitor is allowed
// ads (never members). The row ships hidden because the HTML is shared.
//
// AdSense throws if push() finds no unfilled <ins>, so push only when this
// unit has no status yet (a Turbo restore or back navigation can reconnect a
// filled one).
export default class extends Controller {
  connect() {
    // A Turbo preview is a cached snapshot shown for an instant; the real
    // render connects us again.
    if (document.documentElement.hasAttribute("data-turbo-preview")) return

    onAllowed(() => {
      if (!this.element.isConnected) return
      this.element.classList.remove("hidden")
      const ins = this.element.querySelector("ins.adsbygoogle")
      if (!ins || ins.hasAttribute("data-adsbygoogle-status")) return
      try {
        ;(window.adsbygoogle = window.adsbygoogle || []).push({})
      } catch (_) {
        // AdSense refused the push; the unit stays empty.
      }
    })
  }
}
