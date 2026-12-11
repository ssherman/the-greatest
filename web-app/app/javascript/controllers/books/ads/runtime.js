import { shouldForceRealLoad } from "./policy"

// Per-document state for the books ads, shared by every controller instance.
// Turbo replaces <body> on each visit, so each visit connects a fresh
// controller; what must survive them lives here at module level.
//
// Why a module flag and not a DOM query for "already loaded": Turbo merges
// <head> on soft visits and may drop an injected <script> element, but the
// script has already run and cannot run twice.
//
// Why real loads: AdSense Auto ads place units once per document and do not
// survive a Turbo body swap. Within a document we keep navigation soft, and
// force a real load for the first click after thresholdMs, and for any visit
// that leaves the ad pages.

const LAST_LOAD_KEY = "tg:ads:last_load"

let config = null
let decision = "wait"
let allowed = false
let scriptLoaded = false
let lastVisitUrl = null
const queue = []

export function readConfig() {
  const meta = document.querySelector('meta[name="tg-ads-config"]')
  if (!meta) return null
  return {
    client: meta.dataset.client,
    scriptUrl: meta.dataset.scriptUrl,
    gridSlot: meta.dataset.gridSlot,
    realLoadAfterMs: Number(meta.dataset.realLoadAfterMs)
  }
}

export function setDecision(next) {
  decision = next
}

export function adsLoaded() {
  return allowed
}

// AdSense identifies the publisher by the client query parameter.
function scriptSrc(cfg) {
  const url = new URL(cfg.scriptUrl, window.location.href)
  if (!url.searchParams.has("client")) url.searchParams.set("client", cfg.client)
  return url.toString()
}

export function allow(cfg) {
  if (allowed) return
  allowed = true
  config = cfg
  const script = document.createElement("script")
  script.async = true
  script.crossOrigin = "anonymous"
  script.src = scriptSrc(cfg)
  // Callbacks wait for the script itself: a blocked or failed adsbygoogle.js
  // never fires load, so ad UI that depends on it stays hidden.
  script.addEventListener("load", () => {
    scriptLoaded = true
    queue.splice(0).forEach((callback) => callback())
  })
  document.head.appendChild(script)
  try {
    sessionStorage.setItem(LAST_LOAD_KEY, String(Date.now()))
  } catch (_) {
    // Storage blocked: lastLoadAt reads as null, so every click is a real load.
  }
}

// Runs callback once AdSense has loaded in this document. Never runs if the
// script is blocked or fails, or for visitors who are not allowed ads.
export function onAllowed(callback) {
  if (scriptLoaded) callback()
  else queue.push(callback)
}

function lastLoadAt() {
  try {
    const raw = sessionStorage.getItem(LAST_LOAD_KEY)
    return raw == null ? null : Number(raw)
  } catch (_) {
    return null
  }
}

// Registered once per document, at module load.
document.addEventListener("turbo:visit", (event) => {
  lastVisitUrl = event.detail.url
})

document.addEventListener("turbo:click", (event) => {
  if (!config) return
  const force = shouldForceRealLoad({
    decision,
    adsLoaded: allowed,
    lastLoadAt: lastLoadAt(),
    now: Date.now(),
    thresholdMs: config.realLoadAfterMs
  })
  // Cancelling turbo:click hands the click back to the browser.
  if (force) event.preventDefault()
})

// A page without the marker (membership, account pages, errors) must never
// render over loaded ad code, so that visit becomes a real load.
document.addEventListener("turbo:before-render", (event) => {
  if (!allowed || event.detail.newBody.dataset.tgAdsPage === "1") return
  event.preventDefault()
  window.location.assign(lastVisitUrl || window.location.href)
})
