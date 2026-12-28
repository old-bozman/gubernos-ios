#!/bin/bash
# Before every TestFlight upload: the iPhone app in its own simulator against a throwaway Mac server (a fresh vault from
# the gubernos kit, never the owner's). Checks what a new person goes through:
#   1. a fresh install, no Mac            → the setup screen (offline, nothing to show)
#   2. paired to the server               → the Mac's page renders; the phone pulls its copy of the vault (Mirror.swift)
#   3. the server stopped                 → the offline app renders on that copy; a task made offline waits in the outbox
#   4. the server back                    → the task reaches the server's vault, the outbox empties
#   5. Settings                           → This iPhone shows the app's own settings, and a change reaches the app
#   6. this iPhone alone, no Mac          → the day's file, a new and a completed task and a change queued by the
#                                           app itself reach the owner's folder (on a /private/var/… path, as on an iPhone);
#                                           a bug report reaches the relay (a stand-in)
#   7. another folder picked              → the page shows that folder's tasks without a restart
#   8. nothing crashed                    → no crash report from the app or its widgets (iOS loads the widgets on install;
#                                           a widget that aborts leaves every widget of the app blank)
# Screenshots of each step go to the printed folder. Exit 1 on the first failed check.
#   scripts/sim-test.sh            (builds first: scripts/build.sh sim)
#   scripts/sim-test.sh --no-build
set -euo pipefail
cd "$(dirname "$0")/.."
GUB="${GUBERNOS_DIR:-$HOME/dev/gubernos}"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/gubernos-simtest.XXXXXX")"
PORT=4795 NAME="Gubernos sim-test" APP=.build/dd/Build/Products/Debug-iphonesimulator/Gubernos.app
SERVER_PID=""
stop_server() { if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi; SERVER_PID=""; }
trap stop_server EXIT
fail() { echo "✗ $1"; echo "  screenshots and logs: $OUT"; stop_server; exit 1; }
ok() { echo "✓ $1"; }
touch "$OUT/.start" # crash reports newer than this are this run's (step 5)

[[ "${1:-}" == --no-build ]] || ./scripts/build.sh sim >/dev/null
[[ -d "$APP" ]] || fail "no simulator build at $APP"

# its own simulator, so the owner's simulators keep their state
dev=$(xcrun simctl list devices available | grep -F "$NAME (" | grep -oE '[0-9A-F-]{36}' | head -1 || true)
if [[ -z "$dev" ]]; then
  type=$(xcrun simctl list devices available | grep -m1 -oE 'iPhone [0-9]+( Pro)?' ) # the model of an iPhone simulator this Xcode has
  dev=$(xcrun simctl create "$NAME" "$type")
fi
xcrun simctl boot "$dev" 2>/dev/null || true
xcrun simctl bootstatus "$dev" -b >/dev/null

# the server: a fresh kit vault in $OUT
start_server() {
  ( cd "$GUB" && GUBERNOS_VAULT="$OUT/vault" GUBERNOS_DATA_DIR="$OUT/data" GUBERNOS_CONFIG_DIR="$OUT/config" GUBERNOS_PAIR_FILE="$OUT/data/pair.json" \
    GUBERNOS_BACKUP_DIR="$OUT/backups" GUBERNOS_NO_NOTIFY=1 GUBERNOS_MACCAL_BIN=/nonexistent GUBERNOS_TRIAGE=0 GUBERNOS_CLAUDE_BIN=/nonexistent GUBERNOS_CODEX_BIN=/nonexistent GUBERNOS_GEMINI_BIN=/nonexistent GUBERNOS_STT_PYTHON=/nonexistent GUBERNOS_MAC_FOCUS=0 GUBERNOS_FEEDBACK_RELAY= GUBERNOS_FEEDBACK_INBOX= GUBERNOS_PUSH_RELAY= \
    PORT=$PORT GUBERNOS_PROXY_PORT=$((PORT + 1)) HOST=127.0.0.1 exec node server.js >> "$OUT/server.log" 2>&1 ) &
  SERVER_PID=$!
  for _ in $(seq 1 50); do curl -sf -o /dev/null "http://127.0.0.1:$PORT/api/settings" && return 0; sleep 0.2; done
  fail "the test server didn't start (see $OUT/server.log)"
}
node "$GUB/scripts/kit.mjs" vault --vault "$OUT/vault" --name Tester >/dev/null
mkdir -p "$OUT/data" "$OUT/config"

since=""
launch() { # launch [ENV=VALUE…]: (re)start the app; logs after this point are its own
  xcrun simctl terminate "$dev" app.gubernos 2>/dev/null || true
  since=$(date '+%Y-%m-%d %H:%M:%S')
  env "$@" xcrun simctl launch "$dev" app.gubernos >/dev/null
}
shell_log() { xcrun simctl spawn "$dev" log show --start "$since" --style compact --predicate 'subsystem == "app.gubernos" AND category == "shell"' 2>/dev/null | grep -oE '(mode|mirror) .*' || true; }
wait_log() { # wait_log PATTERN SECONDS
  for _ in $(seq 1 "$2"); do shell_log | grep -qE "$1" && return 0; sleep 1; done
  return 1
}
# the page really drew itself: app.js fills the top bar and the main column (a page that only answered, or a broken app.js,
# leaves them empty or on boot.js's "Reading…"). The app writes what it shows (GUBERNOS_JS, debug builds) to page.json.
PAGE_JS='window.webkit.messageHandlers.gubernos.postMessage({op:"write",path:"/data/page.json",text:JSON.stringify({top:document.querySelector("#topbar")?.innerText||"",main:document.querySelector("#main")?.innerText||""})})'
page_drawn() { # page_drawn STEP
  local f; f="$(data_dir)/gubernos-data/page.json"
  for _ in $(seq 1 25); do [[ -s "$f" ]] && break; sleep 1; done
  [[ -s "$f" ]] || fail "$1: the page never reported in (its scripts didn't run)"
  node -e 'const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));if(!p.top.trim()||!p.main.trim()||/^(Reading|Still reading|Couldn)/.test(p.main.trim())){console.error(JSON.stringify(p).slice(0,200));process.exit(1)}' "$f" || fail "$1: the page is blank"
  rm -f "$f"
}
shot() { xcrun simctl io "$dev" screenshot "$OUT/$1.png" >/dev/null 2>&1 || true; }
data_dir() { echo "$(xcrun simctl get_app_container "$dev" app.gubernos data)/Library/Application Support"; }

# 1. fresh install, no Mac
xcrun simctl uninstall "$dev" app.gubernos 2>/dev/null || true
xcrun simctl install "$dev" "$APP"
xcrun simctl spawn "$dev" defaults delete app.gubernos 2>/dev/null || true
launch
wait_log 'mode offline ready=false' 25 || fail "1. fresh install: expected the setup screen (offline, nothing to show); log: $(shell_log | tail -3)"
shot 1-setup; ok "1. fresh install, no Mac → the setup screen"

# 2. paired to the server: its page, and the copy for offline
start_server
xcrun simctl spawn "$dev" defaults write app.gubernos macAddress "http://127.0.0.1:$PORT"
launch "SIMCTL_CHILD_GUBERNOS_JS=$PAGE_JS"
wait_log 'mode online' 25 || fail "2. expected the Mac's page; log: $(shell_log | tail -3)"
page_drawn "2. the Mac's page"
wait_log 'mirror pulled changed=true' 30 || fail "2. the phone didn't pull its copy; log: $(shell_log | tail -3)"
want=$(curl -sf "http://127.0.0.1:$PORT/api/mirror?since=0" | node -p 'JSON.parse(require("fs").readFileSync(0)).paths.length')
have=$(find "$(data_dir)/mirror" -name '*.md' | wc -l | tr -d ' ')
[[ "$have" == "$want" ]] || fail "2. the copy has $have files, the server $want"
sleep 3; shot 2-online; ok "2. paired → the Mac's page; the copy has all $have files"
# the app's own log (Gubernos/AppLog.swift): the page's lines reach it, and the server (the developer's own, as here) gets it
grep -q 'page: state in' "$(data_dir)/app-log.txt" 2>/dev/null || fail "2. the page's lines aren't in the app's log: $(tail -3 "$(data_dir)/app-log.txt" 2>/dev/null)"
grep -q 'looked for the Mac .* → online' "$OUT"/data/device-logs/*.log 2>/dev/null || fail "2. the server didn't get the app's log"
ok "2. the app's log: kept on the phone, shared with the developer's own Mac"

# 3. the server stopped: offline on the copy; a new task waits in the outbox
stop_server
launch SIMCTL_CHILD_GUBERNOS_SELFTEST=1 "SIMCTL_CHILD_GUBERNOS_JS=$PAGE_JS"
wait_log 'mode offline ready=true mirror=true' 30 || fail "3. expected offline on the copy; log: $(shell_log | tail -3)"
page_drawn "3. the offline app"
for _ in $(seq 1 20); do grep -q 'Selftest from the iOS app' "$(data_dir)/gubernos-data/outbox.json" 2>/dev/null && break; sleep 1; done
grep -q 'Selftest from the iOS app' "$(data_dir)/gubernos-data/outbox.json" 2>/dev/null || fail "3. the task made offline isn't in the outbox"
[[ -z "$(grep -rl 'Selftest from the iOS app' "$(data_dir)/mirror" 2>/dev/null)" ]] || fail "3. the offline task was written into the Mac's copy"
shot 3-offline; ok "3. Mac away → offline on the copy; the new task waits for the Mac"

# 4. the server back: the task arrives
start_server
launch "SIMCTL_CHILD_GUBERNOS_JS=$PAGE_JS"
wait_log 'mode online' 25 || fail "4. expected the Mac's page again; log: $(shell_log | tail -3)"
page_drawn "4. the Mac's page"
for _ in $(seq 1 20); do grep -rlq 'Selftest from the iOS app' "$OUT/vault/10_tasks" 2>/dev/null && break; sleep 1; done
grep -rlq 'Selftest from the iOS app' "$OUT/vault/10_tasks" || fail "4. the offline task didn't reach the server"
[[ "$(cat "$(data_dir)/gubernos-data/outbox.json" 2>/dev/null || echo '[]')" == "[]" ]] || fail "4. the outbox didn't empty"
sleep 2; shot 4-back; ok "4. Mac back → the task reached it, the outbox is empty"

# 4b. closed halfway through sending: what the Mac has is off the queue, the rest is not. A Mac that saves the first change
# and never answers the second
queue="$(data_dir)/gubernos-data/outbox.json"
stop_server
xcrun simctl terminate "$dev" app.gubernos 2>/dev/null || true
at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
first='{"method":"POST","url":"/api/items","body":"{\"text\":\"Sent first\"}","at":"'"$at"'","why":"sim-test"}'
second='{"method":"POST","url":"/api/items","body":"{\"text\":\"Sent second\"}","at":"'"$at"'","why":"sim-test"}'
echo "[$first,$second]" > "$queue"
node -e 'let n=0;require("http").createServer((q,r)=>{if(q.method==="POST"&&q.url==="/api/items"&&++n>1)return;r.writeHead(200,{"content-type":"application/json"}).end("{}")}).listen(+process.argv[1],"127.0.0.1")' "$PORT" &
SERVER_PID=$!
sleep 1; launch
for _ in $(seq 1 12); do grep -q 'Sent first' "$queue" || break; sleep 1; done
xcrun simctl terminate "$dev" app.gubernos 2>/dev/null || true
grep -q 'Sent first' "$queue" && fail "4b. the change the Mac has is still in the queue"
grep -q 'Sent second' "$queue" || fail "4b. the change the Mac never answered is gone"
stop_server
# …and one the Mac saved without the phone hearing goes again: still one item
echo "[$first,$second]" > "$queue"
start_server
curl -sf -o /dev/null -X POST -H 'content-type: application/json' -H "X-Gubernos-At: $at" -d '{"text":"Sent first"}' "http://127.0.0.1:$PORT/api/items"
launch
for _ in $(seq 1 25); do [[ "$(cat "$queue" 2>/dev/null || echo '[]')" == "[]" ]] && break; sleep 1; done
[[ "$(cat "$queue" 2>/dev/null || echo '[]')" == "[]" ]] || fail "4b. the outbox didn't empty"
for t in 'Sent first' 'Sent second'; do
  n=$(grep -rl "$t" "$OUT/vault/01_inbox" "$OUT/vault/80_archive" 2>/dev/null | wc -l | tr -d ' ')
  [[ "$n" == 1 ]] || fail "4b. “$t” is in the vault $n times"
done
ok "4b. closed halfway through sending → the rest is sent at the next start, nothing twice"

# 5. Settings → This iPhone: the page asks the app for its settings (op native) and switches one (op setNative)
SET_JS='location.hash="#/settings"; setTimeout(async () => { const h = window.webkit.messageHandlers.gubernos; const before = await h.postMessage({ op: "native" }); const after = await h.postMessage({ op: "setNative", key: "checkins", value: !before.checkins }); await new Promise((r) => setTimeout(r, 1500)); const groups = [...document.querySelectorAll(".settings h2.set-g")].map((x) => x.textContent); const rows = [...document.querySelectorAll(".settings .set-row .set-l")].map((l) => l.firstChild.textContent.trim()); h.postMessage({ op: "write", path: "/data/native.json", text: JSON.stringify({ before, after, groups, rows }) }); }, 1500)'
f="$(data_dir)/gubernos-data/native.json"
for try in 1 2; do # a page that loads slowly can miss the script's moment: once more
  launch "SIMCTL_CHILD_GUBERNOS_JS=$SET_JS"
  for _ in $(seq 1 30); do [[ -s "$f" ]] && break; sleep 1; done
  [[ -s "$f" ]] && break
done
[[ -s "$f" ]] || fail "5. Settings: the page never reported in"
node -e 'const n=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")),mac=process.argv[2];const no=(m)=>{console.error(m+": "+JSON.stringify(n).slice(0,400));process.exit(1)};
  if(n.before.mac!==mac) no("the app gave another Mac address");
  if(n.after.checkins===n.before.checkins) no("the switch didn’t reach the app");
  if(n.groups[0]!=="This iPhone") no("no This iPhone group");
  for(const r of ["Mac","Reminders","Voice without the Mac"]) if(!n.rows.includes(r)) no("no "+r+" row");
  for(const r of ["Model","Calendar","iPhone and other devices"]) if(n.rows.includes(r)) no(r+" shows on the phone");' "$f" "http://127.0.0.1:$PORT" || fail "5. Settings → This iPhone"
sleep 1; shot 5-settings; ok "5. Settings → This iPhone: the app's own settings, changed from the page; the Mac's stay on the Mac"

stop_server
xcrun simctl terminate "$dev" app.gubernos 2>/dev/null || true

# 6. this iPhone alone: a folder and no Mac. #1 set on the page, and an inbox item the app queued (the watch), are saved into it
xcrun simctl spawn "$dev" defaults delete app.gubernos macAddress
node "$GUB/scripts/kit.mjs" vault --vault "$OUT/alone" --name Tester >/dev/null
ALONE="$(cd "$OUT/alone" && pwd -P)" # /private/var/…, as a folder picked on an iPhone: new files were refused there (2026-12-28)
echo '[{"method":"POST","url":"/api/items","body":"{\"text\":\"Said to the watch\",\"source\":\"watch\"}","at":"'"$(date -u +%Y-%m-%dT%H:%M:%SZ)"'","why":"from the watch"}]' > "$queue"
launch "SIMCTL_CHILD_GUBERNOS_VAULT=$ALONE" 'SIMCTL_CHILD_GUBERNOS_JS=fetch("/api/day/one", { method: "PUT", body: JSON.stringify({ text: "Alone on the phone" }) }).then(() => fetch("/api/tasks", { method: "POST", body: JSON.stringify({ title: "Done on the phone" }) })).then((r) => r.json()).then((t) => fetch("/api/tasks/" + t.id + "/complete", { method: "POST", body: "{}" }))'
wait_log 'mode offline ready=true mirror=false' 30 || fail "6. expected the phone on its own folder; log: $(shell_log | tail -3)"
for _ in $(seq 1 20); do grep -rq 'Alone on the phone' "$OUT/alone/50_reviews/daily" 2>/dev/null && break; sleep 1; done
grep -rq 'Alone on the phone' "$OUT/alone/50_reviews/daily" 2>/dev/null || fail "6. the day's file isn't in the folder"
grep -rq 'Alone on the phone' "$OUT/alone/10_tasks" || fail "6. the new task isn't in the folder"
for _ in $(seq 1 10); do grep -rq 'Done on the phone' "$OUT/alone/80_archive" 2>/dev/null && break; sleep 1; done
grep -rq 'Done on the phone' "$OUT/alone/80_archive" 2>/dev/null || fail "6. the completed task isn't in the folder's archive"
grep -rq 'Said to the watch' "$OUT/alone/01_inbox" || fail "6. what the app queued isn't in the folder"
[[ "$(cat "$queue" 2>/dev/null || echo '[]')" == "[]" ]] || fail "6. changes still wait for a Mac there isn't: $(cat "$queue")"
shot 6-alone; ok "6. this iPhone alone → the day's file, a new and a completed task and the app's queue are saved into the folder"
# …and a bug report from it goes to the developer's relay (here a stand-in), through the app: a page can't send it
node -e 'require("http").createServer((q,r)=>{let b="";q.on("data",(d)=>b+=d);q.on("end",()=>{require("fs").writeFileSync(process.argv[2],q.method+" "+q.url+"\n"+b);r.end(JSON.stringify({issue:7,key:"k"}))})}).listen(+process.argv[1],"127.0.0.1")' $((PORT + 2)) "$OUT/report.txt" &
RELAY_PID=$!
launch "SIMCTL_CHILD_GUBERNOS_VAULT=$ALONE" "SIMCTL_CHILD_GUBERNOS_RELAY=http://127.0.0.1:$((PORT + 2))" 'SIMCTL_CHILD_GUBERNOS_JS=document.querySelector("[data-act=report]").click(); document.querySelector("#fb-text").value = "A report from the phone alone"; document.querySelector("#fb-send").click()'
for _ in $(seq 1 25); do grep -rq 'report #7' "$OUT/alone/10_tasks" 2>/dev/null && break; sleep 1; done
kill "$RELAY_PID" 2>/dev/null || true
grep -q '^POST /feedback$' "$OUT/report.txt" 2>/dev/null || fail "6. the bug report didn't reach the relay"
grep -q 'A report from the phone alone' "$OUT/report.txt" || fail "6. the bug report came without its text"
grep -rq 'report #7' "$OUT/alone/10_tasks" || fail "6. the bug report's task isn't in the folder"
shot 6-report; ok "6. this iPhone alone → a bug report reaches the developer's relay, its task is in the folder"

# 7. another folder picked in Settings
node "$GUB/scripts/kit.mjs" vault --vault "$OUT/other" --name Tester >/dev/null
mkdir -p "$OUT/other/10_tasks"
printf -- '---\ntype: task\ntitle: "Only in the other folder"\nstatus: new\npriority: planned\nassigned: me\ndue: %s\n---\n\n# Only in the other folder\n' "$(date +%Y-%m-%d)" > "$OUT/other/10_tasks/other.md"
page="$(data_dir)/gubernos-data/page.json"; rm -f "$page"
# a change that needs a Mac waits: it belongs to the first folder and is set aside with it
echo '[{"method":"POST","url":"/api/timers/x/stop","body":"{}","at":"'"$(date -u +%Y-%m-%dT%H:%M:%SZ)"'","why":"sim-test"}]' > "$queue"
launch "SIMCTL_CHILD_GUBERNOS_VAULT=$ALONE" "SIMCTL_CHILD_GUBERNOS_SWITCH_VAULT=$OUT/other" "SIMCTL_CHILD_GUBERNOS_JS=$PAGE_JS"
for _ in $(seq 1 40); do grep -q 'Only in the other folder' "$page" 2>/dev/null && break; sleep 1; done
grep -q 'Only in the other folder' "$page" 2>/dev/null || fail "7. the page still shows the first folder: $(head -c 300 "$page" 2>/dev/null)"
[[ "$(cat "$queue" 2>/dev/null || echo '[]')" == "[]" ]] || fail "7. the first folder's waiting change came along: $(cat "$queue")"
grep -qE 'timers.{1,2}x.{1,2}stop' "$(data_dir)"/gubernos-data/outbox-*.json 2>/dev/null || fail "7. the first folder's waiting change is lost" # Swift writes / as \/
shot 7-other; ok "7. another folder → the page shows its tasks, the first one's waiting changes are set aside"
# …and the same folder picked again, its path spelled another way (/private/var is /var): its queue stays
xcrun simctl terminate "$dev" app.gubernos 2>/dev/null || true
echo '[{"method":"POST","url":"/api/timers/y/stop","body":"{}","at":"'"$(date -u +%Y-%m-%dT%H:%M:%SZ)"'","why":"sim-test"}]' > "$queue"
prefs="$(xcrun simctl get_app_container "$dev" app.gubernos data)/Library/Preferences/app.gubernos" # what the app itself wrote
xcrun simctl spawn "$dev" defaults delete "$prefs" folderPath # written again when the folder is picked
real="$(cd "$OUT/other" && pwd -P)"; [[ "$real" != "$OUT/other" ]] || real="$OUT/./other"
launch "SIMCTL_CHILD_GUBERNOS_VAULT=$OUT/other" "SIMCTL_CHILD_GUBERNOS_SWITCH_VAULT=$real"
for _ in $(seq 1 30); do xcrun simctl spawn "$dev" defaults read "$prefs" folderPath >/dev/null 2>&1 && break; sleep 1; done
xcrun simctl spawn "$dev" defaults read "$prefs" folderPath >/dev/null 2>&1 || fail "7. the same folder wasn't picked again"
sleep 2
grep -qE 'timers.{1,2}y.{1,2}stop' "$queue" 2>/dev/null || fail "7. the same folder picked again lost its waiting change"
ok "7. the same folder again → its waiting change stays"
xcrun simctl terminate "$dev" app.gubernos 2>/dev/null || true

# 8. nothing crashed: the simulator's crash reports land in the Mac's DiagnosticReports, with the simulator's id inside
sleep 5 # the report is written a moment after the crash
crashed=$(find "$HOME/Library/Logs/DiagnosticReports" -name 'Gubernos*.ips' -newer "$OUT/.start" -exec grep -l "$dev" {} + 2>/dev/null || true)
if [[ -n "$crashed" ]]; then
  cp $crashed "$OUT/" 2>/dev/null || true
  fail "8. crashed: $(echo "$crashed" | xargs -n1 basename | tr '\n' ' ')(reports copied to the folder)"
fi
ok "8. nothing crashed (app, widgets)"
echo "all good · screenshots: $OUT"
