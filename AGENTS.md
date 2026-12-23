# Working on Gubernos for iPhone (for any coding agent)

The native shell (iPhone, Apple Watch, widgets) around the web app in [gubernos](https://github.com/old-bozman/gubernos). What each part does and
how to build: [README.md](README.md). The rules of the web app's repo hold here too: read its `AGENTS.md` before changing anything the page and
the shell share (`local/boot.js` there, `Gubernos/WebView.swift` and `Gubernos/Outbox.swift` here).

- The repo is public: no personal values, keys or real vault content.
- `web/` and `Gubernos.xcodeproj` are generated and not committed. Change `project.yml`, and the web app in its own repo.
- The app bundles its page: a change to the bridge between them needs a pull request in both repos, on branches of the same name, shipped together.

## Working from any session

Every session (cloud, the developer's Mac, another machine) does the whole job itself; the rules are in gubernos `AGENTS.md` → Working from any
session. Here:

- **The simulator check**: put the label `sim-check` on the pull request when it's ready, not on every push. GitHub builds the app with gubernos from the
  branch of the same name (or `dev`), runs `scripts/sim-test.sh` and comments with the result (`.github/workflows/sim.yml`). To run it again, add
  the label again. No other Mac jobs: GitHub has few free Macs, and a job may wait for one. If none came, try later.
- **Merge to `main`** after the owner's yes, with a passed simulator check on the last commit.
- TestFlight builds are still made on a Mac signed in to the developer's team (`scripts/build.sh testflight`); a new one needs a higher
  `MARKETING_VERSION` than the App Store has. An App Store submission and any other change in App Store Connect need the owner's yes.

## Testing changes

- `scripts/sim-test.sh` builds the app and runs it in its own simulator against a throwaway server and vault. For a branch of gubernos, set both
  `GUBERNOS_APP` and `GUBERNOS_DIR` to its checkout. A new behaviour of the shell gets a step there.
- **A queue, a retry or a replay gets a "half saved, then restarted" test**: one of the change's files is written, another is refused, the app starts
  again. The change must end up made once: no second task, nothing lost. The page's side is tested in gubernos (`tests/`).
- Never test writes against the real vault: `SIMCTL_CHILD_GUBERNOS_VAULT=<a copy>`.
- The simulator doesn't cover notification buttons, the watch or Apple Health. Say so when a change touches them; they need a real iPhone.
