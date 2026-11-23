# Run from the dotfiles checkout: bash tests/forgejo-oidc-readiness.sh
set -euo pipefail

fake_curl() {
  local outcome
  read -r outcome <&3 || return 99
  case "$outcome" in
    exit:*) return "${outcome#exit:}" ;;
    *) printf '%s' "$outcome" ;;
  esac
}
fake_sleep() { [[ "$1" == 5 ]]; }
export -f fake_curl fake_sleep

run_case() {
  local expected=$1 outcomes=$2 message=$3 retries=$4 output rc=0
  output=$(bash modules/hosted-services/forgejo/wait-for-oidc.sh     https://auth.example.invalid/discovery fake_curl fake_sleep 3<<<"$outcomes" 2>&1) || rc=$?
  local line count=0
  while IFS= read -r line; do
    if [[ "$line" == *'; retrying ('* ]]; then ((count += 1)); fi
  done <<<"$output"
  if [[ "$rc" != "$expected" || "$output" != *"$message"* || "$count" != "$retries" ]]; then
    printf 'Unexpected exit %s and %s retries:
%s
' "$rc" "$count" "$output" >&2
    exit 1
  fi
}

run_case 0 200 '' 0
run_case 0 $'502
503
504
200' 'HTTP 504' 3
run_case 0 $'exit:7
exit:28
200' 'curl exit 28' 2
run_case 1 $'404
200' 'HTTP 404 (not retrying)' 0
run_case 1 $'exit:60
200' 'curl exit 60 (not retrying)' 0
printf -v unavailable '503
%.0s' {1..12}
run_case 1 "$unavailable" 'after 12 attempts (last failure: HTTP 503)' 11
printf 'Forgejo OIDC readiness: 6 tests passed
'
