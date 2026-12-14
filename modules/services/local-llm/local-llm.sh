#!/usr/bin/env bash
set -euo pipefail

service=llama-swap.service
verification_service=local-llm-model-verify.service
strata_prepare_service=local-llm-strata-prepare.service

usage() {
	cat <<'EOF'
Usage: local-llm <command> [model]

Commands:
  up             Start llama-swap and wait for it to become healthy
  warm [model]   Load a model (default: the configured default) with a tiny request
  down           Stop llama-swap and every model server
  restart        Restart llama-swap and wait for it to become healthy
  status         Show the systemd service state, endpoint health and running models
  health         Query the llama-swap health endpoint
  models         List the models llama-swap serves
  unload         Stop every running model server (frees the GPU)
  logs           Follow the llama-swap journal on Grill
  verify-model   Perform an explicit full SHA-256 llama.cpp model verification
  prepare-strata Download and prepare Qwen4 for Strata (background; follow with strata-logs)
  strata-logs    Follow the Strata preparation journal on Grill
EOF
}

run_on_server() {
	if [[ $LOCAL_LLM_IS_SERVER == true ]]; then
		"$@"
	else
		# Arguments are fixed by this script; expansion on the client is intentional.
		# shellcheck disable=SC2029
		ssh "$LOCAL_LLM_SERVER_HOST" "$@"
	fi
}

control_service() {
	local action=$1
	local unit=${2:-$service}
	run_on_server sudo -n /run/current-system/sw/bin/systemctl "$action" "$unit"
}

authorized_curl() {
	local api_key
	api_key=$(<"$LOCAL_LLM_API_KEY_FILE")
	printf 'header = "Authorization: Bearer %s"\n' "$api_key" | curl --config - "$@"
}

server_root=${LOCAL_LLM_BASE_URL%/v1}

follow_journal() {
	local unit=$1
	if [[ $LOCAL_LLM_IS_SERVER == true ]]; then
		exec journalctl --follow --unit "$unit"
	else
		exec ssh "$LOCAL_LLM_SERVER_HOST" journalctl --follow --unit "$unit"
	fi
}

wait_until_healthy() {
	local deadline=$((SECONDS + LOCAL_LLM_START_TIMEOUT_SECONDS))
	while ((SECONDS < deadline)); do
		if authorized_curl --fail --silent --show-error "$LOCAL_LLM_HEALTH_URL" >/dev/null 2>&1; then
			printf 'llama-swap is ready at %s\n' "$LOCAL_LLM_BASE_URL"
			return 0
		fi
		sleep 1
	done

	echo "Timed out waiting for $LOCAL_LLM_HEALTH_URL after $LOCAL_LLM_START_TIMEOUT_SECONDS seconds" >&2
	return 1
}

command=${1:-}
case "$command" in
up)
	control_service start
	wait_until_healthy
	;;
warm)
	control_service start
	wait_until_healthy
	payload=$(jq -n --arg model "${2:-$LOCAL_LLM_DEFAULT_MODEL}" '{
      model: $model,
      messages: [{role: "user", content: "Reply with exactly: ready"}],
      temperature: 0,
      max_tokens: 8,
      stream: false,
      chat_template_kwargs: {
        enable_thinking: false,
        preserve_thinking: true
      }
    }')
	authorized_curl \
		--fail \
		--silent \
		--show-error \
		--max-time "$LOCAL_LLM_START_TIMEOUT_SECONDS" \
		--header 'Content-Type: application/json' \
		--data "$payload" \
		"$LOCAL_LLM_BASE_URL/chat/completions" |
		jq '{model, content: .choices[0].message.content, usage}'
	;;
models)
	authorized_curl --fail --silent --show-error "$LOCAL_LLM_BASE_URL/models" | jq -r '.data[].id'
	;;
unload)
	authorized_curl --fail --silent --show-error --request POST "$server_root/api/models/unload"
	echo
	;;
down)
	control_service stop
	;;
restart)
	control_service restart
	wait_until_healthy
	;;
status)
	run_on_server /run/current-system/sw/bin/systemctl --no-pager status "$service" || true
	if authorized_curl --fail --silent "$LOCAL_LLM_HEALTH_URL" >/dev/null; then
		printf 'Endpoint: %s\n' "$LOCAL_LLM_BASE_URL"
		authorized_curl --fail --silent "$server_root/running" | jq .
	else
		echo "Endpoint is unavailable: $LOCAL_LLM_BASE_URL" >&2
		exit 1
	fi
	;;
health)
	authorized_curl --fail --silent --show-error "$LOCAL_LLM_HEALTH_URL"
	echo
	;;
verify-model)
	control_service start "$verification_service"
	echo "Pinned local model full verification passed"
	;;
prepare-strata)
	run_on_server sudo -n /run/current-system/sw/bin/systemctl start --no-block "$strata_prepare_service"
	echo "Started $strata_prepare_service; follow it with: local-llm strata-logs"
	;;
strata-logs)
	follow_journal "$strata_prepare_service"
	;;
logs)
	follow_journal "$service"
	;;
*)
	usage >&2
	exit 2
	;;
esac
