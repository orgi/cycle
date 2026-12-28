# Store launch plan: Google Play + App Store

Status 2026-12-14: planning. Each step names who does it — **you** (accounts, money, legal,
anything signed in your name) or **code** (changes in this repository, done as releases like
any other). Tick items off here as they land, and move settled facts into CLAUDE.md.

## Already decided

* **Free, nothing to buy in the app.** No in-app purchases, tips, ads or subscriptions, and
  no donation link or button inside the app. That keeps the app "non-trader" under the EU
  Digital Services Act on both stores, so neither store shows your home address and phone
  number to EU users. See "Store release & monetisation" in CLAUDE.md.
* **Donations go through GitHub Sponsors**, on the repository page only
  (`.github/FUNDING.yml`, README "Supporting Radl").
* **Feedback has one home: the GitHub issues page**, with three forms (Problem, Idea,
  Question; `.github/ISSUE_TEMPLATE/`). The app links to it from Settings → About
  (`lib/core/project_links.dart`), and both store listings use it as the support URL.
* **Licence:** GPL-3.0-or-later plus the app-store permission in `NOTICE.md`. The source has
  to stay public, and Settings → About links to it.
* **Names stay as they are.** Package / bundle id `com.cycleapp.cycle`, so the installed
  phones can switch to store updates without uninstalling.

## Phase 0: GitHub (now)

- [ ] **You:** apply for GitHub Sponsors (github.com/sponsors → your personal account): a
      bank account through Stripe and the W-8BEN tax form (non-US). Approval takes a few
      days.
- [ ] **You:** once approved, tick *Settings → General → Features → Sponsorships* in the
      repository. Only then does the **Sponsor** button appear.
- [ ] Merge the community files (`.github/FUNDING.yml`, `.github/ISSUE_TEMPLATE/`, README)
      into `main`. GitHub reads them only from the default branch.
- [x] **Code:** Settings → About → "Questions, ideas, problems" and "Source code".

## Phase 1: app changes (code, one MINOR release)

Both platforms:

- [ ] **Licences screen:** Flutter's `showLicensePage` from About. It lists every package's
      licence from `LicenseRegistry`. Register the extra licences there too: the mapsforge
      render themes (LGPL-3.0), Radl's own GPL plus the NOTICE.md permission, and the data
      credits (ODbL, CC BY 4.0).
- [ ] **Privacy policy:** `docs/privacy.md`, published with GitHub Pages
      (e.g. `https://orgi.github.io/cycle/privacy`). Link it from About and from both listings. It
      must say what leaves the phone (the list in CLAUDE.md, "Store release &
      monetisation"); that nothing else does (no analytics, no accounts, no tracking); that
      sync goes only to the rider's own server; that Apple Health is written to, never read;
      and that OpenAndroMaps is reached in the browser.
- [ ] **Review/demo path:** reviewers are rarely anywhere near Monaco, so the demo map
      shows nothing around them. Either ship a demo that starts on the Monaco map
      with the demo route, or explain it in the review notes. Without that, "the map is
      empty" can count as an incomplete app (App Store guideline 2.1).
- [ ] **You:** ask OpenAndroMaps for written permission to use their "Others" install link
      from an app in the stores. Their terms forbid direct links to their files. Radl
      already goes only through their page, but a store app is commercial distribution in
      their eyes too.

Android:

- [ ] **Store build without `MANAGE_EXTERNAL_STORAGE`.** Play grants "All files access"
      only to file managers, backup apps and similar. A `store` flavor removes it
      (`tools:node="remove"`), leaving OruxMaps import with only "Pick database file"; the
      sideloaded build keeps it.
- [ ] **versionCode scheme for the App Bundle.** The phones run split-per-ABI APKs whose
      versionCode carries an ABI offset (A33: 4097 for build 2097). An AAB without the
      offset (2097) is *lower*, so Play would never update those installs. Give the AAB
      `10000 + build` and keep it above the sideloaded codes from then on.
- [ ] **Play App Signing with the existing release key** ("use existing app signing key",
      uploaded encrypted with Google's PEPK tool) plus a new, separate upload key. Then a
      Play-installed Radl has the same signature as the sideloaded one, and the phones move
      to Play updates with their data intact. If you let Google make a new key, every
      sideloaded phone would need an uninstall first.
- [ ] **16 KB memory pages:** Play requires native libraries aligned to 16 KB for apps that
      target Android 15+. Flutter's engine is aligned; check the plugins' libraries
      (sqlite3, …) with `zipalign -c -P 16 -v 4` on the AAB's APKs, or in Play Console's App
      bundle explorer.
- [x] Target API 36 (required for new apps and updates since 31 Aug 2026): Flutter 3.50's
      default.
- [x] `BLUETOOTH_SCAN` has `neverForLocation`; the legacy Bluetooth permissions stop at
      API 30.
- [x] No `ACCESS_BACKGROUND_LOCATION`: recording runs as a *location* foreground service
      started from the visible app, so Play's background-location review doesn't apply.

iOS:

- [ ] **iPhone only for the first release** (`TARGETED_DEVICE_FAMILY` "1,2" → "1"). With
      iPad listed, the listing needs iPad screenshots and review may test on an iPad.
- [ ] **Privacy manifest** `ios/Runner/PrivacyInfo.xcprivacy`: no tracking, no tracking
      domains; required-reason APIs for Radl's own code — file timestamps (C617.1: the
      backup and map lists `stat` their files) and UserDefaults (CA92.1). The plugins ship
      their own manifests; check them in the archive's privacy report on CI.
- [ ] `ITSAppUsesNonExemptEncryption` = false in `Info.plist` (Radl only uses the
      system's HTTPS), so no export-compliance question on every upload.
- [ ] **Signed store build on CI:** an Apple Distribution certificate (CSR made with
      openssl on Linux; no Mac needed), an App Store provisioning profile with HealthKit,
      and an App Store Connect API key, all as GitHub secrets. Then a tag-triggered job runs
      `flutter build ipa` with an export-options plist and uploads to TestFlight
      (`xcrun altool --upload-app --apiKey …`, or fastlane). Uploads must be built with
      Xcode 26 / the iOS 26 SDK (since 28 Apr 2026); `macos-latest` should be — print
      `xcodebuild -version` in the job to be sure.
- [ ] **Before April 2027:** uploads then need the iOS 27 SDK and a deployment target of
      at least iOS 15 (it's 13.0 now).

## Phase 2: accounts (you)

- [ ] **Google Play Console**, personal account: USD 25 once, ID check, and a contact email
      that's shown publicly on the listing (a separate address for Radl is worth it). Declare
      **non-trader**.
- [ ] **Apple Developer Program**, individual: USD 99 a year. The listing shows your legal
      name as the seller. Declare **non-trader** in App Store Connect (Business → Digital
      Services Act). A free Apple ID can't publish.
- [ ] **Register `com.cycleapp.cycle`** in the paid Apple account. If the free account that
      Impactor signs with registered that exact id, enrol with the same Apple ID so it
      carries over.
- [ ] **Reserve "Radl"** in App Store Connect early: app names are unique on the App Store.
      Check the name in the trademark registers too (DPMA / EUIPO, class 9).
- [ ] **Android developer verification:** from 2027, certified Android phones only install
      apps from registered developers, sideloaded APKs included (starting September 2026 in
      four pilot countries, worldwide from about January 2027). Register `com.cycleapp.cycle`
      with the release key in the Play Console, so APKs sideloaded outside Play (friends,
      test phones) keep installing.

## Phase 3: Android closed test → production

- [ ] Upload the AAB to a **closed testing** track. A personal account created after
      Nov 2023 must keep **at least 12 opted-in testers for 14 days in a row** before it can
      apply for production. Recruit them early: friends, a cycling club. Internal testers
      don't count.
- [ ] Meanwhile, App content in Play Console:
  - privacy policy URL
  - app access: everything works without a login; sync needs the rider's own server
  - ads: none
  - content rating (IARC questionnaire)
  - target audience: not children
  - data safety form (approximate location to Open-Meteo, the radar tiles to DWD and EUMETNET,
    nothing collected by you)
  - health apps declaration (activity tracking)
  - **foreground service declaration**: the *location* type for ride recording, with a
    short video of starting a ride and turning the screen off
- [ ] Store listing:
  - title, e.g. "Radl – bike computer" (≤ 30 characters)
  - short description (≤ 80) and full description (≤ 4000), English + German
  - icon 512 px (`assets/branding/store/play_store_icon_512.png` ✓)
  - feature graphic 1024 × 500 (to make)
  - 2-8 phone screenshots (`tool/screenshots`)
  - category: Health & Fitness, or Maps & Navigation
  - website / support: the GitHub page
- [ ] Production access review (usually up to 7 days), then release.

## Phase 4: iOS TestFlight → App Store

- [ ] TestFlight: internal testers right away. External testers (up to 10 000) need a
      short Beta App Review.
- [ ] App Privacy labels: the same facts as the data safety form. Approximate location goes
      to Open-Meteo, not linked to the user and not used for tracking. Apple Health data
      stays on the phone.
- [ ] Age rating questionnaire (Apple's 2025 ratings; Radl should come out at the lowest).
- [ ] Screenshots: the 6.9" iPhone size (1320 × 2868 or 1290 × 2796) is required. The minis
      can't produce it, and Android screenshots would break guideline 2.3.3. Take them on
      CI in the iOS simulator (an iPhone 16/17 Pro Max), with an integration test driving
      the app.
- [ ] **Review notes:**
  - no account needed
  - background location records the ride with the screen off (guideline 2.5.4)
  - Bluetooth is for heart-rate, speed, cadence and power sensors
  - Apple Health is write-only, after each ride, opt-in
  - how to get a map (the OpenAndroMaps page) and the demo route
- [ ] Support URL = the GitHub issues page; privacy policy URL; category Health & Fitness.

## Risks to keep in mind

* **The Sponsor button on the support page.** The support URL and About's links lead to
  GitHub, whose repository header shows **Sponsor**. Apple has at times rejected apps whose
  linked pages ask for donations (guidelines 3.1.1 / 3.2.2; only approved nonprofits may
  collect them). The link itself names no donation, and many open-source apps link to their
  GitHub, so it should pass. If review objects, point the support URL and the About link at
  a GitHub Pages support page (next to the privacy policy) that links to the issue forms
  without the header.
* **Fewer than 12 testers** delays the Play launch by however long it takes to find them;
  the 14 days restart for each new app on the account.
* **OpenAndroMaps says no** → the store builds lose in-app map installs. Riders would then
  download the zip in the browser and open it in Radl (a file-open path that doesn't exist
  yet), or the maps come from another source.
* **Open-Meteo's free API is for non-commercial use.** A free app with donations outside it
  fits; revisit if that ever changes (CLAUDE.md, weather).

## Later / optional

* F-Droid: a natural home for a GPL app with no tracking. It builds from source and signs
  with its own key unless the build is reproducible, so its installs would be a separate
  update channel from Play's.
* GitHub Releases with APKs for riders without Play (needs the developer verification
  above from 2027).
