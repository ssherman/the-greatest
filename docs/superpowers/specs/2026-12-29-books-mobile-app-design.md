# Books mobile app: native iPhone first

Status: approved by Shane 2026-12-30. This is the overview. Each increment listed under "Order of work" gets
its own design; the first is `2026-12-29-mobile-app-api-access-design.md`.

## Why

Shane wants The Greatest Books on phones as a real app, not the website in a frame: the major features of
the site, plus one thing the site cannot do, which is point the camera at a book cover and get that book's
page. Books only for now.

Shane, 2026-12-29: "i want this app to be native and not just a website".

## Goals

- A native iPhone app, built first, that also looks right on an iPad and on iPhone Duo (Apple's folding
  iPhone: 5.4 inches closed, 7.6 inches open).
- The API grows to cover everything the app needs. The Android app is built afterwards on the same API,
  with no new endpoints of its own.
- Scan a cover, or the barcode on the back, and land on the book.
- Sign in with the account a reader already has on the site, by any of the five methods the site offers.

## Not goals

- Android, until the iPhone app is in the App Store.
- Music and games.
- Ads in the app.
- Buying a membership in the app. That is a later release, through Apple's In-App Purchase.
- In the first version: Goodreads import, custom rankings, CSV downloads, API tokens, corrections, list
  submissions and news. These stay on the website.

**It has failed if** it feels like the website in a wrapper, if an existing reader cannot get into their
own account, or if it opens the paid API to anyone who is not using the app.

## Approaches

1. **Fully native, Swift and SwiftUI, on the API (picked by Shane).** Best feel and the least App Store
   review risk. Every screen is written for the app, the API has to cover every feature first, and
   Android repeats the screens in Kotlin later.
2. Hotwire Native: a native shell with native tabs, sign-in and scan, showing the site's own pages for
   the rest. Fastest to a first release and one UI to maintain. Rejected: it is the website in a frame
   for most screens.
3. Expo / React Native. One codebase for both phones, but a third UI stack beside the site, and the
   industry move in 2026 is away from it toward native.

Flutter, Compose Multiplatform and Skip were looked at and dropped: each adds a stack with no gain here.

## Decisions

Shane's, 2026-12-28 and 2026-12-29:

- Native Swift, iPhone first, then Android on the same API.
- The app is free. No ads.
- The first version treats every account the same. Recommendations are the only paid feature in it, and
  everyone gets the free level. Paying members get their full features in the app when membership is
  sold there.
- Signed out, a reader can browse rankings, search, open book and author pages, and scan. The library,
  ratings, reviews, recommendations, reading goals and profile need an account.
- Sign-in is native, through Firebase's iPhone SDK, with all five methods: Google, Apple, Facebook, X,
  and email with a password.
- Saved searches are wanted but come last in the first version, if they fit.

- A signed-out reader should not run into errors because of API limits (2026-12-30).

Claude's calls (not yet confirmed line by line):

- The app never shows a rate-limit error for ordinary use. If the API answers 429 it keeps what is on
  screen, waits the time the API names, and tries again.

- The app lives in `ios/` at the repository root, a sibling of `web-app/`. An API change and the screen
  that uses it then land in one pull request.
- The app's API client is generated from `web-app/config/api/v1/openapi.yaml`. The contract is already
  tested against every endpoint, and the Android client will be generated from the same file.
- Rails work is done on the Linux machine. Swift work is done by an agent on Shane's MacBook, because
  Xcode runs only on macOS. Camera work is tested on a real iPhone.

## First version

Signed out:

- Rankings with the site's filters, year rankings, categories.
- Search for books and authors.
- Book pages (description, rank, lists it is on, similar books, reviews) and author pages.
- Lists and their books.
- Cover scan.

Signed in, as well:

- The library: read, reading, want to read, favorites and custom lists.
- Ratings and reviews.
- Recommendations (free level).
- Reading goals.
- Profile.
- Delete my account.
- Saved searches, last, if they fit.

## Three screen widths

One app serves all three. Wider screens get a sidebar and a list beside its detail, never a stretched
phone screen.

- Phone, and iPhone Duo closed: tabs along the bottom (Rankings, Search, Scan, Library, Profile).
- iPhone Duo open: list and detail side by side.
- iPad: sidebar, list and detail.

iPhone Duo and iOS 27 came out after the model writing this was trained. The app design must be written
from Apple's current documentation, not from memory.

## What the API lacks today

Present already: rankings, filters, search, books, authors, lists, similar books, categories, countries,
languages, and the reader's own lists (the library).

Missing:

- **A way in for the app.** Every call needs a paid membership and a token the member makes by hand.
  The app needs its own sign-in, access for free accounts, and reading while signed out, without making
  the API free for everything else.
- **Scan:** find a book by ISBN; identify a book from a photo of its cover.
- **Reader features:** ratings and reviews, recommendations, reading goals, profile, saved searches.
- **Account deletion.** Both app stores require it inside the app.

## Cover scan

1. The camera looks for a barcode first. Reading it happens on the phone and costs nothing. The ISBN goes
   to the API, which answers with the book when the catalogue holds that ISBN.
2. With no barcode, the app sends a reduced photo to Rails. A low-cost vision model reads the title and
   author off the cover, and the site's own search finds the book. The model only transcribes; matching
   is ours.
3. The app shows the match, or up to four candidates to tap when it is unsure.
4. With no match, it offers the site's existing "request this book" flow.

Expected cost is $2 to $5 for every 10,000 scans. Nobody has published how accurate this is on real
covers, so the scan increment starts by testing about 100 real photos, some of them not in English,
before the screen is built. Apple requires asking the reader before a photo is sent to an outside AI
service, so the first scan shows a one-time notice.

## Store rules that shape the design

- Apple requires that paid features working in an app can also be bought through In-App Purchase. The
  first version has no feature that depends on membership, so this does not arise.
- An app that offers Google or Facebook sign-in must offer Sign in with Apple. It does.
- An app must work without an account where an account is not needed. Browsing and scan do.
- Account deletion must be reachable inside the app.
- From April 2027 Apple accepts only apps built with the iOS 27 SDK.

## Order of work

Each step has its own design and plan.

1. Shane: renew the Apple developer account (done 2026-12-30), install the current Xcode on the MacBook.
2. API: a way in for the app (app sign-in, free accounts, signed-out reading).
3. A trial app on the Mac that signs in and loads the top books. It proves the Mac, Xcode and agent setup
   and the new API before real screens depend on them. It is thrown away.
4. App: rankings, filters, search, book and author pages, lists, on all three widths.
5. App: sign-in and the library.
6. Scan: the 100-photo test, the API, the screen.
7. Ratings and reviews, recommendations, reading goals, profile, account deletion, each API first.
8. Saved searches, if they fit.
9. TestFlight, the store listing, the privacy form, App Store review.
10. Android.

Later: membership sold in the app, push notifications, scanning a whole shelf, music and games.

## Not verified

- How App Review treats an app like this in practice. The rules above are read from Apple's published
  guidelines.
- Whether Shane's MacBook runs the Xcode version that the iOS 27 SDK needs.
- Scan accuracy, until the 100-photo test.
