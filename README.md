# Gubernos for iPhone

[![Download on the App Store](https://gubernos.app/app-store-badge.svg)](https://apps.apple.com/app/gubernos/id6825759260)

Gubernos is a personal operating system: tasks, habits, the week's wins and a daily reflection in plain Markdown files in
your own iCloud, with AI on your own key or your own Mac. Free, no account. This repo is its iPhone and Apple Watch app.

A native shell around the Gubernos web app ([gubernos](https://github.com/old-bozman/gubernos)), separate from it: nothing here
changes the web app or its deployment.

- **With the Mac** — the Mac answers at its address (Tailscale): the app shows the Mac's Gubernos app, the full thing (agents,
  chat, voice, Google). Same as the home-screen web app, minus Web Push (keep the home-screen app for notifications).
- **The phone alone** — no Mac, or the Mac not reachable: the app shows the copy of the web app bundled inside (`web/`, built from gubernos) over the system folder in
  iCloud you picked. Everything reads and every change saves **straight to the phone's iCloud copy**: before a change the
  app re-reads the files changed elsewhere (the Mac, Obsidian, an agent) and applies the change to the fresh text;
  writes and moves are coordinated (`Gubernos/VaultStore.swift`). If a write fails, that change waits in a queue and goes
  to the Mac when it is reachable (`Gubernos/Outbox.swift`). Risk left: editing the same task on two devices within
  iCloud's sync delay can leave an iCloud conflict copy. With the owner's own API key (Gemini, Anthropic or OpenAI, kept
  in the Keychain) the phone runs the setup talk, the chat, next steps, inbox suggestions, voice into tasks and time
  estimates itself; agents and the calendar in Plan the day need the Mac. How it works: gubernos `local/boot.js` runs `lib/core-routes.js` in the page; this
  shell hands it the vault's files and writes new ones (`Gubernos/VaultStore.swift`, coordinated with iCloud).

On the phone alone, the day's file (`50_reviews/daily/`, check-ins, Health values, the plan) is never written to iCloud from the
phone: those changes wait in the outbox and the Mac merges them. Any other file is written only when the phone has its
latest version (iCloud status current and unchanged since the page read it); otherwise the change also goes to the Mac.
While with the Mac the app keeps its own copy of the Mac's settings (week start, habits…) for the phone alone.

The mode is checked at launch and whenever the app comes back to the foreground; while on its own and on screen it checks again every 15 s and on any network change (Wi-Fi, cellular, the Tailscale VPN coming up), so it switches to the Mac by itself.

**Quick capture from outside the app**
- **Add to Gubernos** (App Intent, `Gubernos/Intents.swift`): Siri ("Add to Gubernos", "Добавь в Gubernos"), the Shortcuts app, the Action
  button, Back Tap. Asks for the text, parses it with the web app's quick-add parser (`web/parse.js` in JavaScriptCore —
  dates, times, #project, p1, @agent, repeats) and writes the task to the vault without opening the app; a time sets a
  reminder (`Gubernos/QuickCapture.swift`).
- **Share → Gubernos** (`GubernosShare/`, share extension): a page, a link or text from any app (Safari, Telegram, YouTube…) to
  the inbox, with an optional note on what it's for. The Mac reads the page into the item and its triage agent says
  what it is (gubernos `lib/triage.js`); without the Mac it waits in the App Group queue. Its signing profile needs an
  Apple ID in Xcode once (`share.yml`, `GUBERNOS_SHARE`): until then `build.sh device` leaves it out.
- **Widget** (home screen, lock screen) and a **control** (Control Center, lock screen, Action button) that open the app
  straight into quick add via `gubernos://add` (`GubernosWidget/`). The widget shows Today (and overdue) / Inbox counts: the page
  sends them (op `counts`) and the app keeps them in the App Group `group.app.gubernos` (`Shared/AppGroup.swift`).
- **Gubernos Habits** widget (`GubernosWidget/HabitsWidget.swift`): the protocol on now, tap a habit to check it off. The Mac's
  address comes from the app's Settings (App Group; Edit Widget can override it). Without the Mac a tap shows at once
  and waits in the App Group's queue; the app moves it into its outbox and the Mac gets it when it's back.

**Notification buttons** (`Gubernos/Reminders.swift` → `Actions`), on the iPhone and, mirrored, on the watch: a reminder —
Done / In 1 hour / Tomorrow; an agent's result (the push shows its last word) — Accept & close / Accept / Send back… (said
or typed); an agent blocked — Reply…; the protocol's next habit — Done / Minimum / Skip (a quit habit: Kept / Slipped).
They act without opening the app: the Mac now, or the outbox (`Gubernos/Mac.swift`). The Mac's pushes name the same
categories (gubernos `lib/notify.js`).

**Apple Watch** (`GubernosWatch/`, embedded in the iPhone app; `GubernosWatchWidget/` = the complications). Everything goes through
the iPhone app (`Gubernos/WatchLink.swift`, WatchConnectivity): the watch can't reach the Mac's Tailscale address.
- **Voice note → inbox**: opening the app (setting), the "Gubernos note" complication (`gubernoswatch://record`) or the Action
  button (Shortcut "Record a Gubernos note") starts recording; ↑ sends it. The audio goes to the phone as a file (queued if
  the phone is away), Whisper on the Mac transcribes it and it becomes an inbox item (`source: watch`, `suggestion:
  note`); without the Mac the iPhone recognizes it and the item waits in the outbox; the text comes back to the watch.
  Siri: "Note in Gubernos" (dictated text).
- **Protocol**: today's habits by block (the one that is now first: AM / Day / PM), the "Protocol" complication
  (`gubernoswatch://protocol`) opens it. Tap = done (again = undo; a quit habit: kept), a habit with a timer opens it (swipe
  right: Done / Undo); swipe left: Minimum, Skip, Slipped. Habits filled in from Health / Oura or on Daily reflection are
  shown only. Without the Mac the cached habits are kept, but a new day starts them unchecked; back after 10+ minutes
  the app starts from its home screen, as after a restart.
- **Habit timers**: habits measured in minutes, a length, a countdown with a ring; the Mac adds the minutes when it ends
  (gubernos `lib/timers.js`), Finish counts the minutes so far, Discard nothing. The end taps the wrist ~3.5 s and stops
  (`GubernosWatch/Alarm.swift`: a mindfulness session from the start, up to an hour, WKBackgroundModes mindfulness; a
  smart alarm couldn't stop by itself) plus a local notification. Timers started on the phone or the Mac show too (and
  tap on the watch once the watch app has been opened while they run).
- Installing on the watch needs the watch registered for development once: Developer Mode on the watch, then the
  iPhone connected with Xcode → Window → Devices and Simulators showing the watch; then `build.sh device` signs for it
  and the watch app installs with the iPhone app (Watch app on the iPhone → Gubernos → Install, if it doesn't by itself).

**Log a habit** (App Intent, `Gubernos/Intents.swift`): the Shortcuts app, Siri ("Log a habit in Gubernos"), the Action button and
automations — an NFC tag (Shortcuts → Automation → NFC → Log a habit: Cold plunge), a Focus turning on or off, arriving
somewhere. Done / the minimum / skip today, with an optional value. Sent to the Mac; without it, queued in the outbox and
sent when the Mac is back. A **Protocol** widget and Control Center button open the Protocol screen (`gubernos://protocol`).

**Apple Health for habits** (`Gubernos/Health.swift`): a habit with `auto: health:<metric>` (gubernos → Protocol →
Edit → Auto) is checked off from Health — steps, active energy, water, daylight, mindful minutes, workouts, wake / bedtime.
The page asks (op `health`) for today and yesterday when it loads, at most every 15 minutes.
The one write: a finished countdown of a `health:mindful` habit (phone, Mac or watch) is saved as a mindful session
(gubernos `GET /api/timers/health`), before each read and when the watch asks for the day; once per timer. Needs the HealthKit capability
in the signing profile, which only Xcode issues: on a new Apple ID / team, once `./scripts/build.sh`, open Gubernos.xcodeproj,
Run (⌘R) on the iPhone (Xcode adds HealthKit to the profile); from then on `./scripts/build.sh device` as usual.
`GUBERNOS_HEALTHKIT=false ./scripts/build.sh …` builds without HealthKit (until that first Run).

## Build and install on your iPhone (paid Apple Developer team)

Needs Xcode (App Store) with the iOS platform, and your Apple ID in Xcode → Settings → Accounts.

```
./scripts/build.sh          # web bundle from ../gubernos + app icon + Gubernos.xcodeproj (installs XcodeGen via brew)
open Gubernos.xcodeproj
```

In Xcode: target Gubernos → Signing & Capabilities → Team: your team (`build.sh` takes the first one in Xcode, or `$DEVELOPMENT_TEAM`).
Connect the iPhone by cable, pick it as the destination, ⌘R. On the iPhone: Settings → Privacy & Security → Developer
Mode → on (first time), and Settings → General → VPN & Device Management → trust your developer certificate.

A paid Apple Developer team signs for **a year** and has App Groups. A free Personal Team still builds,
but the signature lasts 7 days and there is no App Group: the widgets then show no counts and the habits widget needs
its own Mac address (Edit Widget).

First launch: **Start a new system** (an empty folder picked or made in the Files picker gets the starter kit from
the gubernos repo's `kit/` — `web/kit.json`; no Mac needed) or **Use my existing folder** (Obsidian's iCloud folder → the system folder, or
wherever the vault is), and in ⚙ (or the web app's Settings → iPhone app) the Mac address, e.g.
`https://<your-mac>.<tailnet>.ts.net` — or scan the code in the Mac's Settings → Your Mac → iPhone and other devices → Show code.

The product name people see is one build setting, `APP_NAME` in project.yml (home screen, Share sheet, watch, Siri);
the web app's is the `application-name` meta in gubernos `public/index.html`. Every target has a `PrivacyInfo.xcprivacy`
(App Store uploads need them; the app's lists what a bug report the owner sends can hold, the same as the App Privacy
answers in gubernos `docs/app-store.md`; the others collect nothing), and the apps say
`ITSAppUsesNonExemptEncryption = false` (HTTPS only).

`./scripts/build.sh sim` builds and runs it in the simulator. Debug builds read two launch variables for tests:
`SIMCTL_CHILD_GUBERNOS_VAULT=<vault copy>` (skip the folder picker) and `SIMCTL_CHILD_GUBERNOS_SELFTEST=1` (create one task through
the app's API on launch). In the simulator use `http://127.0.0.1:4747` as the Mac address — `*.ts.net` names may not
resolve on the Mac itself.

## Updating

After changes in gubernos: `./scripts/build-web.sh`, then ⌘R in Xcode. `web/VERSION` shows which gubernos commit is inside.

## Layout

| | |
|---|---|
| `Gubernos/GubernosApp.swift` | app entry, root view: with the Mac or the phone alone |
| `Gubernos/Shell.swift` | which mode: is the Mac reachable (`/api/state` within 3 s) |
| `Gubernos/WebView.swift` | WKWebView, `app://local/` → bundled `web/`, the `gubernos` message bridge (load / write / settings), mic permission, external links |
| `Gubernos/VaultStore.swift` | the picked folder (bookmark), reading all `.md` (iCloud placeholders requested), writing new files only |
| `Gubernos/SetupViews.swift` | first-launch folder picker, settings sheet |
| `project.yml` | XcodeGen spec (the `.xcodeproj` is generated, not committed) |
| `scripts/` | `build.sh`, `build-web.sh`, `make-icon.sh` |

## License

MIT ([LICENSE](LICENSE)). The bundled web app and its third-party code (yaml, ISC; qrcode-generator, MIT) come from
gubernos: see its `THIRD_PARTY_NOTICES.md`; the app shows the license texts under Settings → About → Licenses.
