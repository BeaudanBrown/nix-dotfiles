# Called by Forgejo preStart. Each probe takes at most 5s; 12 probes and
# 11 delays take at most 115s, excluding process startup.
set -euo pipefail

url=$1
curl=$2
sleep=$3

for ((attempt = 1; attempt <= 12; attempt++)); do
  if status=$("$curl" --disable --silent --show-error --connect-timeout 3 --max-time 5 \
    --output /dev/null --write-out "%{http_code}" -- "$url"); then
    case "$status" in
      200) exit 0 ;;
      502|503|504) failure="HTTP $status" ;;
      *) printf "Forgejo OIDC discovery failed at %s: HTTP %s (not retrying)\n" "$url" "$status" >&2; exit 1 ;;
    esac
  else
    code=$?
    case "$code" in
      5|6|7|28|52|55|56) failure="curl exit $code" ;;
      *) printf "Forgejo OIDC discovery failed at %s: curl exit %s (not retrying)\n" "$url" "$code" >&2; exit 1 ;;
    esac
  fi

  if ((attempt < 12)); then
    printf "Forgejo OIDC discovery not ready at %s (%s); retrying (%s/12)\n" "$url" "$failure" "$attempt" >&2
    "$sleep" 5
  fi
done

printf "Forgejo OIDC discovery did not become ready at %s after 12 attempts (last failure: %s)\n" "$url" "$failure" >&2
exit 1
