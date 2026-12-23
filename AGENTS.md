# Working on Gubernos for iPhone (for any coding agent)

The native shell (iPhone, Apple Watch, widgets) around the web app in [gubernos](https://github.com/old-bozman/gubernos). What each part does and
how to build: [README.md](README.md). The rules of the web app's repo hold here too: read its `AGENTS.md` before changing anything the page and
the shell share (`local/boot.js` there, `Gubernos/WebView.swift` and `Gubernos/Outbox.swift` here).

- The repo is public: no personal values, keys or real vault content.
- `web/` and `Gubernos.xcodeproj` are generated and not committed. Change `project.yml`, and the web app in its own repo.
- The app bundles its page: a change to the bridge between them needs a pull request in both repos, on branches of the same name, shipped together.

## Two sessions: cloud and the developer's Mac

- **A cloud session** opens a pull request to `main` and stops there. The description says what was not checked. The session on the developer's Mac
  reviews it and the owner says when to merge.
- **The simulator check is the Mac session's.** Don't run it on GitHub's Mac runners and don't add temporary workflows for it (2026-12-23: over an
  hour, no result; the same run on the Mac passed). Write "needs the simulator check on the Mac" in the pull request.
- TestFlight builds are made on the Mac. An App Store submission and any other change in App Store Connect need the owner's yes.

## Testing changes

- `scripts/sim-test.sh` builds the app and runs it in its own simulator against a throwaway server and vault. For a branch of gubernos, set both
  `GUBERNOS_APP` and `GUBERNOS_DIR` to its checkout. A new behaviour of the shell gets a step there.
- **A queue, a retry or a replay gets a "half saved, then restarted" test**: one of the change's files is written, another is refused, the app starts
  again. The change must end up made once: no second task, nothing lost. The page's side is tested in gubernos (`tests/`).
- Never test writes against the real vault: `SIMCTL_CHILD_GUBERNOS_VAULT=<a copy>`.
- The simulator doesn't cover notification buttons, the watch or Apple Health. Say so when a change touches them; they need a real iPhone.
