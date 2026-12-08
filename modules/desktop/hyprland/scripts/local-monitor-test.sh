#!/usr/bin/env bash
# Fixture test for local-monitor. Usage: local-monitor-test.sh <script> (jq on PATH).
# A fake hyprctl serves fixture JSON from $FIXTURES and logs each dispatch.
set -euo pipefail

script="$1"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
log="$work/dispatch.log"

cat >"$work/bin/hyprctl" <<'FAKE'
#!/usr/bin/env bash
if [[ $1 == -j ]]; then
	cat "$FIXTURES/$2.json"
elif [[ $1 == dispatch ]]; then
	shift
	echo "$1" >>"$DISPATCH_LOG"
	echo ok
fi
FAKE
chmod +x "$work/bin/hyprctl"

fail=0
# run <name> <subcommand> <expected dispatch or ''>
run() {
	local name="$1" sub="$2" expected="$3" actual
	: >"$log"
	FIXTURES="$work" DISPATCH_LOG="$log" PATH="$work/bin:$PATH" bash "$script" "$sub"
	actual="$(<"$log")"
	if [[ $actual == "$expected" ]]; then
		echo "ok   $name"
	else
		echo "FAIL $name: expected '$expected', got '$actual'"
		fail=1
	fi
}

monitors() { # monitors <focused-name> <stream-id> (locals are ids 0 and 1)
	jq -n --arg f "$1" --argjson sid "$2" '[
    {id:0,name:"DP-1",focused:($f=="DP-1"),activeWorkspace:{id:1,name:"ghostty"}},
    {id:1,name:"DP-2",focused:($f=="DP-2"),activeWorkspace:{id:2,name:"Brave"}},
    {id:$sid,name:"STREAM",focused:($f=="STREAM"),activeWorkspace:{id:99,name:"streaming"}}
  ]' >"$work/monitors.json"
}
activewindow() { # activewindow <address> <workspace-name>
	jq -n --arg a "$1" --arg w "$2" '{address:$a,workspace:{name:$w}}' >"$work/activewindow.json"
}
clients() {
	cat >"$work/clients.json"
}

activewindow 0xa ghostty
echo '[]' | clients

monitors DP-1 2
run "focus from DP-1 goes to DP-2" focus 'hl.dsp.focus({ monitor = "DP-2" })'
monitors DP-2 2
run "focus from DP-2 wraps to DP-1" focus 'hl.dsp.focus({ monitor = "DP-1" })'
monitors STREAM 2
run "focus from STREAM returns to first local" focus 'hl.dsp.focus({ monitor = "DP-1" })'
monitors DP-2 -1
run "focus ignores STREAM with lowest id" focus 'hl.dsp.focus({ monitor = "DP-1" })'

monitors DP-1 2
run "move-window to next local" move-window 'hl.dsp.window.move({ monitor = "DP-2" })'
monitors DP-2 2
run "move-window wraps past STREAM" move-window 'hl.dsp.window.move({ monitor = "DP-1" })'
monitors STREAM 2
run "move-window does nothing while STREAM focused" move-window ""
monitors DP-1 2
activewindow 0xb streaming
run "move-window never moves a streaming window" move-window ""
echo '{}' >"$work/activewindow.json"
run "move-window with no active window does nothing" move-window ""
activewindow 0xa ghostty

monitors DP-1 2
run "move-workspace to next local" move-workspace 'hl.dsp.workspace.move({ workspace = "name:ghostty", monitor = "DP-2" })'
monitors DP-2 2
run "move-workspace wraps past STREAM" move-workspace 'hl.dsp.workspace.move({ workspace = "name:Brave", monitor = "DP-1" })'
monitors STREAM 2
run "move-workspace does nothing while STREAM focused" move-workspace ""

# Special workspaces (negative IDs) are movable, addressed by name.
monitors DP-1 2
jq '(.[0].activeWorkspace) = {id:-1343,name:"special:scratch"}' "$work/monitors.json" >"$work/m.tmp" && mv "$work/m.tmp" "$work/monitors.json"
run "move-workspace moves a special workspace by name" move-workspace 'hl.dsp.workspace.move({ workspace = "special:scratch", monitor = "DP-2" })'

# Single local monitor: nothing to move to.
jq -n '[{id:0,name:"eDP-1",focused:true,activeWorkspace:{id:1,name:"1"}}]' >"$work/monitors.json"
run "focus with one monitor does nothing" focus ""
run "move-window with one monitor does nothing" move-window ""

# window-previous: fixtures carry focusHistoryID (0 = most recent).
monitors DP-1 2
activewindow 0xa ghostty
clients <<'JSON'
[
  {"address":"0xa","mapped":true,"hidden":false,"monitor":0,"workspace":{"name":"ghostty"},"focusHistoryID":0},
  {"address":"0xs","mapped":true,"hidden":false,"monitor":2,"workspace":{"name":"streaming"},"focusHistoryID":1},
  {"address":"0xb","mapped":true,"hidden":false,"monitor":1,"workspace":{"name":"Brave"},"focusHistoryID":2},
  {"address":"0xc","mapped":true,"hidden":false,"monitor":0,"workspace":{"name":"Slack"},"focusHistoryID":3}
]
JSON
run "window-previous skips the stream window" window-previous 'hl.dsp.focus({ window = "address:0xb" })'

monitors STREAM 2
activewindow 0xs streaming
run "window-previous from STREAM returns to newest local" window-previous 'hl.dsp.focus({ window = "address:0xa" })'

clients <<'JSON'
[{"address":"0xs","mapped":true,"hidden":false,"monitor":2,"workspace":{"name":"streaming"},"focusHistoryID":0}]
JSON
run "window-previous with only a stream window does nothing" window-previous ""

exit "$fail"
