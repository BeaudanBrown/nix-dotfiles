# shellcheck shell=bash
# Navigation that ignores the headless Moonlight output. "Local" monitors are
# every monitor except $LOCAL_MONITOR_EXCLUDE; the matching workspace is never
# moved or focused from these commands.
exclude="${LOCAL_MONITOR_EXCLUDE:-STREAM}"
exclude_workspace="${LOCAL_MONITOR_EXCLUDE_WORKSPACE:-streaming}"

usage() {
	echo "Usage: local-monitor {focus|move-window|move-workspace|window-previous}" >&2
	exit 64
}

# Quote a value as a Lua string literal for use inside a dispatcher expression.
lua_str() {
	jq -Rn --arg s "$1" '$s'
}

# Run one Lua dispatcher expression, e.g. hl.dsp.focus({ monitor = "DP-1" }).
dispatch() {
	local result
	if ! result="$(hyprctl dispatch "$1")" || [[ $result != ok ]]; then
		echo "local-monitor: hyprctl dispatch $1 failed: $result" >&2
		exit 1
	fi
}

monitors="$(hyprctl -j monitors)"

# Name of the local monitor after the focused one (wrapping), or the first
# local monitor when focus is elsewhere. Prints nothing if there is no other
# local monitor.
next_local_monitor() {
	jq -r --arg exclude "$exclude" '
    (map(select(.focused == true))[0].name) as $current
    | (map(select(.name != $exclude)) | sort_by(.id) | map(.name)) as $local
    | ($local | index($current)) as $index
    | (if $index == null then $local[0] else ($local[$index + 1] // $local[0]) end)
    | select(. != null and . != $current)
  ' <<<"$monitors"
}

focused_is_local() {
	jq -e --arg exclude "$exclude" \
		'any(.[]; .focused == true and .name != $exclude)' <<<"$monitors" >/dev/null
}

case "${1:-}" in
focus)
	target="$(next_local_monitor)"
	if [[ -n $target ]]; then
		dispatch "hl.dsp.focus({ monitor = $(lua_str "$target") })"
	fi
	;;

move-window)
	# Never move a window that lives on, or would leave, the stream output.
	focused_is_local || exit 0
	active="$(hyprctl -j activewindow)"
	jq -e --arg ws "$exclude_workspace" \
		'has("address") and .workspace.name != $ws' <<<"$active" >/dev/null || exit 0
	target="$(next_local_monitor)"
	if [[ -n $target ]]; then
		dispatch "hl.dsp.window.move({ monitor = $(lua_str "$target") })"
	fi
	;;

move-workspace)
	focused_is_local || exit 0
	workspace="$(jq -c '
    map(select(.focused == true))[0].activeWorkspace | {id, name}
  ' <<<"$monitors")"
	if [[ "$(jq -r '.name' <<<"$workspace")" == "$exclude_workspace" ]]; then
		exit 0
	fi
	target="$(next_local_monitor)"
	if [[ -n $target ]]; then
		# Address by name: special workspaces have negative IDs that hyprctl parses as flags.
		# Numbered workspaces are named by their number, which "name:" rejects, so use the id.
		name="$(jq -r '.name' <<<"$workspace")"
		if [[ $name =~ ^[0-9]+$ || $name == special:* ]]; then
			selector="$name"
		else
			selector="name:$name"
		fi
		dispatch "hl.dsp.workspace.move({ workspace = $(lua_str "$selector"), monitor = $(lua_str "$target") })"
	fi
	;;

window-previous)
	# Most recently focused window on a local monitor, other than the active one.
	active="$(hyprctl -j activewindow | jq -r '.address // ""')"
	address="$(jq -r --argjson monitors "$monitors" --arg exclude "$exclude" \
		--arg ws "$exclude_workspace" --arg active "$active" '
    ($monitors | map(select(.name != $exclude) | .id)) as $local
    | map(select(
        .mapped == true and .hidden == false
        and (.monitor as $m | $local | index($m) != null)
        and .workspace.name != $ws
        and .address != $active
      ))
    | sort_by(.focusHistoryID)
    | (.[0].address // empty)
  ' < <(hyprctl -j clients))"
	if [[ -n $address ]]; then
		dispatch "hl.dsp.focus({ window = $(lua_str "address:$address") })"
	fi
	;;

*)
	usage
	;;
esac
