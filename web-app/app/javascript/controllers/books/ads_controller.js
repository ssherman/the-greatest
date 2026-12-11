import { Controller } from "@hotwired/stimulus"
import { visitorDecision } from "./ads/policy"
import { adsLoaded, allow, readConfig, registerDecider, setDecision } from "./ads/runtime"

// Decides whether this page shows ads and, if so, loads AdSense once for the
// document (see ads/runtime.js).
//
// Members must never download Google's ad code, and the page HTML is shared
// and cacheable, so the decision is made here from the tg_uid cookie and the
// cached user state (the user-list-state controller; this controller never
// fetches user state itself). Unknown or stale state waits rather than loads.
//
// Auto ads do not survive Turbo body swaps, which is why runtime.js turns some
// clicks into real page loads.
export default class extends Controller {
  connect() {
    this.config = readConfig()
    if (!this.config) return
    // A Turbo preview is a cached snapshot shown for an instant; the real
    // render connects us again.
    if (document.documentElement.hasAttribute("data-turbo-preview")) return

    this._decide = this._decide.bind(this)
    this.events = ["user-list-state:loaded", "user-list-state:updated", "user-list-state:checked", "user-list-state:cleared", "auth:signout"]
    this.events.forEach((name) => window.addEventListener(name, this._decide))
    registerDecider(this._decide)
    this._decide()
  }

  disconnect() {
    if (!this.events) return
    this.events.forEach((name) => window.removeEventListener(name, this._decide))
    this.events = null
  }

  _decide() {
    const uid = this._uid()
    const stateCtrl = this.application.getControllerForElementAndIdentifier(document.body, "user-list-state")
    const decision = visitorDecision({
      uid,
      state: stateCtrl?.state?.() ?? null,
      // needsRecheck, not isStale: isStale reads false while a failed re-check
      // is backed off, and an entry nobody could confirm must not show ads.
      stale: stateCtrl?.needsRecheck?.() ?? true
    })
    setDecision(decision)
    // The marker is only on eligible 2xx pages. Once loaded, stay loaded: a
    // sign-out cannot un-download the script.
    if (decision === "show" && document.body.dataset.tgAdsPage === "1" && !adsLoaded()) allow(this.config)
    // Google injects the anchor, the vignette and ad-intent links into <body>.
    // A Turbo snapshot would clone them, and Back or a preview would put them
    // back without Google's script, so no page of a document with ad code is
    // ever cached. The setting is a <head> meta Turbo swaps out on the next
    // render, so it is set again on every page. Members never get here.
    if (adsLoaded()) window.Turbo?.cache?.exemptPageFromCache?.()
  }

  _uid() {
    const m = document.cookie.match(/(?:^|;\s*)tg_uid=([^;]+)/)
    return m ? decodeURIComponent(m[1]) : null
  }
}
