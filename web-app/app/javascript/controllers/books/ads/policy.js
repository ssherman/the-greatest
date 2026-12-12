// Pure rules for the books ads. No DOM, no storage: runtime.js and the
// controller feed these what they observed.

// Whether this visitor may be shown ads. Members must never download Google's
// ad code, so anything we cannot positively say is a non-member waits.
//   uid   - the tg_uid cookie (null when signed out)
//   state - the cached user-list-state entry, or null
//   stale - true when that entry is due for a re-check
export function visitorDecision({ uid, state, stale }) {
  if (!uid) return "show"
  if (!state || stale) return "wait"
  if (state.membership?.member) return "hide"
  return "show"
}

// Whether a click must become a real page load. Auto ads cannot run again
// after Turbo swaps the body, so once ads are on the page we let the browser
// do a full navigation every so often (thresholdMs) to give them a fresh
// document to place ads in.
export function shouldForceRealLoad({ decision, adsLoaded, lastLoadAt, now, thresholdMs }) {
  return decision === "show" && adsLoaded && (lastLoadAt == null || now - lastLoadAt >= thresholdMs)
}
