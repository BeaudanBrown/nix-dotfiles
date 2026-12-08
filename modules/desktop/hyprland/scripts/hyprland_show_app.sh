#!/usr/bin/env bash

usage() {
	echo "Usage: $0 -a APP_NAME [-c CLASS_NAME] [-t TITLE] [-w WORKSPACE_NAME] [-p]"
	echo "  APP_NAME         Name of the app to show."
	echo "  CLASS_NAME       Optional class name if the app has a different window pid."
	echo "  TITLE            Optional title if the app has a different window pid."
	echo "  WORKSPACE_NAME   Optional workspace if the app has a weird binary."
	echo "  -p               Pull option."
	exit 1
}

# TODO: use the hyprland tag window feature

# Variables to hold argument values
APP_NAME=""
WORKSPACE_NAME=""
CLASS_NAME=""
WINDOW_ID=""
TITLE=""
PULL=false

CUR_WORKSPACE_NAME=$(hyprctl activeworkspace -j | jq -r '.name')

# Parse optional flags
while getopts ":a:c:t:w:p" option; do
	case $option in
	a)
		APP_NAME=${OPTARG}
		;;
	c)
		CLASS_NAME=${OPTARG}
		;;
	t)
		TITLE=${OPTARG}
		;;
	w)
		WORKSPACE_NAME=${OPTARG}
		;;
	p)
		PULL=true
		;;
	?)
		echo "Error: Invalid option -${OPTARG}"
		usage
		;;
	esac
done

if [ -z "$WORKSPACE_NAME" ]; then
	WORKSPACE_NAME="$APP_NAME"
fi

echo "APP_NAME = $APP_NAME"
echo "CLASS_NAME = $CLASS_NAME"
echo "WORKSPACE_NAME = $WORKSPACE_NAME"
echo "TITLE = $TITLE"
echo "PULL = $PULL"
# Ensure there's at least one positional parameter
if [ -z "$APP_NAME" ]; then
	echo "Error: APP_NAME is missing."
	usage
fi

PID_PATH="/tmp/$WORKSPACE_NAME"

find_app_pid() {
	if [[ -n $CLASS_NAME ]]; then
		echo "Searching by classname" >&2
		hyprctl clients -j | jq -r --arg class_name "$CLASS_NAME" \
			'.[] | select(.workspace.name != "streaming") | select((.class | ascii_downcase) == ($class_name | ascii_downcase)) | .pid' | tail -n1
	elif [[ -n $TITLE ]]; then
		echo "Searching by title" >&2
		hyprctl clients -j | jq -r --arg title "$TITLE" '.[] | select(.workspace.name != "streaming") | select(.initialTitle == $title) | .pid' | tail -n1
	else
		echo "Searching by appname" >&2
		hyprctl clients -j | jq -r --arg class_name "$APP_NAME" \
			'.[] | select(.workspace.name != "streaming") | select((.class | ascii_downcase) == ($class_name | ascii_downcase)) | .pid' | tail -n1
	fi
}

# Address of $APP_PID's window outside the Moonlight "streaming" workspace.
# Dispatch by address, not pid: Steam's main window and Big Picture share a pid.
app_address() {
	hyprctl clients -j | jq -r --arg pid "$APP_PID" \
		'[.[] | select(.workspace.name != "streaming") | select(.pid == ($pid | tonumber))] | last | .address // empty'
}

wait_for_app_pid() {
	for _ in {1..50}; do
		APP_PID=$(find_app_pid)
		if [[ -n $APP_PID ]]; then
			echo "$APP_PID"
			return 0
		fi
		sleep 0.1
	done
	return 1
}

# Lua string literal for a value spliced into a dispatcher expression.
lua_str() {
	jq -Rn --arg s "$1" '$s'
}

# Hyprland 0.57 refuses "name:<digits>", and a numbered workspace's name is its
# number, so address those by id and everything else by name.
ws_selector() {
	if [[ $1 =~ ^[0-9]+$ ]]; then
		printf '%s' "$1"
	else
		printf 'name:%s' "$1"
	fi
}

# Run one Lua dispatcher expression through hyprctl.
dispatch() {
	hyprctl dispatch "$1"
}

move_app_to() { # move_app_to <workspace-name> [silent]
	local follow=true
	[[ ${2:-} == silent ]] && follow=false
	dispatch "hl.dsp.window.move({ workspace = $(lua_str "$(ws_selector "$1")"), follow = $follow, window = $(lua_str "address:$(app_address)") })"
}

focus_app() {
	dispatch "hl.dsp.focus({ window = $(lua_str "address:$(app_address)") })"
}

launch_app() {
	echo "Launching $APP_NAME"

	if [ "$PULL" = false ] && [ "$CUR_WORKSPACE_NAME" != "$WORKSPACE_NAME" ]; then
		echo "Launching on app workspace"
		dispatch "hl.dsp.exec_cmd($(lua_str "$APP_NAME"), { workspace = $(lua_str "$(ws_selector "$WORKSPACE_NAME")") })"

		# Some apps (notably Chromium/Brave single-instance launches) can ignore
		# Hyprland's exec workspace token and map on the currently focused
		# workspace.  Correct that first-launch race here so the second keypress
		# is not required to move the window.
		if APP_PID=$(wait_for_app_pid); then
			echo "$APP_PID" >"$PID_PATH"
			move_app_to "$WORKSPACE_NAME"
			focus_app
		fi
	else
		echo "Launching app where it is"
		eval "$APP_NAME"
	fi
	return 0
}

if [ -f "$PID_PATH" ]; then
	APP_PID=$(cat "$PID_PATH")
	echo "File $PID_PATH exists with contents $APP_PID"
	WINDOW_ID=$(hyprctl clients -j | jq -r --arg pid "$APP_PID" '.[] | select(.workspace.name != "streaming") | select(.pid == ($pid | tonumber)) | .id')
fi

if [[ -z $WINDOW_ID ]]; then
	APP_PID=""
	echo "Can't find window with that pid"
	APP_PID=$(find_app_pid)
	if [[ -z $APP_PID ]]; then
		echo "Couldn't find window by classname or none provided, launching app"
		launch_app
		exit 0
	fi
	echo "Found window via classname"
	echo "$APP_PID" >"$PID_PATH"
fi

echo "Process exists"

#App is open somewhere
APP_WORKSPACE=$(hyprctl clients -j | jq -r --arg APP_PID "$APP_PID" \
	'.[] | select(.workspace.name != "streaming") | select(.pid == ($APP_PID | tonumber)) | .workspace.name')

echo "Current workspace is $CUR_WORKSPACE_NAME"
echo "App workspace is $APP_WORKSPACE"

if [ "$CUR_WORKSPACE_NAME" == "$WORKSPACE_NAME" ]; then
	echo "We are on the apps designated workspace"
	if [ "$CUR_WORKSPACE_NAME" == "$APP_WORKSPACE" ]; then
		echo "The app is with us"
		if [ "$PULL" = false ]; then
			echo "Go to previous workspace"
			dispatch "hl.dsp.focus({ workspace = $(lua_str "$(ws_selector "$CUR_WORKSPACE_NAME")") })"
		else
			echo "TODO send all other apps away"
		fi
	else
		echo "The app is not here, bring it back"
		move_app_to "$CUR_WORKSPACE_NAME"
		focus_app
	fi
else
	echo "We are not on the apps designated workspace"
	if [ "$APP_WORKSPACE" == "$CUR_WORKSPACE_NAME" ]; then
		echo "The app is on our current workspace"
		if [ "$PULL" = false ]; then
			echo "Go with it to its workspace"
			move_app_to "$WORKSPACE_NAME"
			focus_app
		else
			echo "Send it to its designated workspace"
			move_app_to "$WORKSPACE_NAME" silent
		fi
	else
		echo "The app is on a different workspace"
		if [ "$PULL" = false ]; then
			echo "Go with it to its workspace"
			move_app_to "$WORKSPACE_NAME"
			focus_app
		else
			echo "Bring it here"
			move_app_to "$CUR_WORKSPACE_NAME"
			focus_app
		fi
	fi
fi
