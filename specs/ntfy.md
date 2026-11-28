# Public ntfy (NAS)

## Scope

NAS hosts `https://ntfy.bepis.lol` for Element X Android UnifiedPush and one
custom notification topic, `test`. Implementation lives in
`modules/hosted-services/ntfy/nas.nix`, selected by `generated/imports/nas.nix`.
No harness/bridge changes, automated alerts, builds or activation are part of
this change. Runtime/phone acceptance remains operator-owned.

The endpoint is **public** so the phone keeps receiving pushes when Tailscale
disconnects. It was tailnet-only until 2026-11-29; that version relied on tailnet
split DNS and a Synapse private-address exception, both now removed.

The existing `hostedServices` helper (with `tailnet = false`) supplies a
Cloudflare DNS-only (`proxied = false`) DDNS record pointing at NAS's WAN IP,
DNS-01 ACME and Nginx HTTPS on the normal public listener. The router forwards
TCP/443 to NAS; nginx terminates TLS itself, so no Cloudflare proxy or tunnel is
involved. The backend listens only on an allocated loopback port; no additional
firewall port is added. Nginx supports WebSockets and disables response
buffering for streaming subscriptions. See [tailscale-proxy.md](./tailscale-proxy.md)
for the shared TLS ingress boundary.

There is no split horizon: the name is no longer in Headscale or NAS CoreDNS, so
tailnet clients and NAS itself (including Synapse) resolve the public address and
reach NAS through router hairpin NAT. Hairpin to another public vhost was
confirmed from grill on 2026-11-29; it must still be checked from NAS after
deployment. The vhost also still answers on NAS's tailnet IP, with the same
access rules.

## Authentication and persistence

- `auth-default-access = deny-all`; signup and topic reservations are disabled.
- SOPS provides `NTFY_AUTH_USERS` with one provisioned non-admin user, `phone`.
- `phone` has read-only access to `up*` UnifiedPush topics and read/write access
  to `test`, but no access to other topics.
- Anonymous clients have write-only access to `up*`, required by UnifiedPush
  application servers. They cannot subscribe or access `test`. **Anyone on the
  internet** who knows a generated push topic can publish to it. For Element X
  this can only cause spurious wake-up pings: the client fetches real message
  content from the homeserver. Never disclose generated `up...` endpoints.
- The web app is disabled (`web-root = disable`); only the API is served.
- The NixOS ntfy module persists the auth database and message cache under
  `/var/lib/ntfy-sh`. Messages are cached for 12 hours; attachments are disabled.
- No Firebase key or upstream ntfy.sh forwarding is configured. Custom message
  payloads are visible to the server and may be stored in the cache: do not send
  passwords or other sensitive data. HTTPS is not end-to-end encryption.
- Removing a provisioned user from `NTFY_AUTH_USERS` deletes that user at the next
  ntfy restart. Change the configured hash to rotate the password, then update
  the saved phone credentials. Do not manage this account separately via CLI.

### Rate limiting

`behind-proxy = true` makes ntfy use the right-most `X-Forwarded-For` address.
Nginx terminates TLS from the router forward, so that is the real client IP and
clients cannot spoof it. Explicit per-visitor limits:

| Setting | Value |
|---|---|
| `visitor-request-limit-burst` / `-replenish` | 60 requests, refilled one per 5s |
| `visitor-message-daily-limit` | 5000 messages |
| `visitor-subscription-limit` | 30 open subscriptions |
| `visitor-subscriber-rate-limiting` | off (UnifiedPush pushes need no live subscriber) |

Hairpinned LAN clients (Synapse on NAS, the phone on home Wi-Fi) may appear as
one visitor address, depending on the router's hairpin NAT. If Synapse pushes
start returning 429, check which address ntfy logs for it before raising limits;
exempting a shared router address would exempt the whole LAN. There is no nginx
rate limiting, fail2ban or geo filtering, matching the other public services.

### Synapse delivery

Synapse's HTTP pusher blocks private and CGNAT addresses (including
`100.64.0.0/10`) by default. With public DNS, NAS resolves `ntfy.bepis.lol` to
its WAN IP, which is not blocklisted, so the former `/32` `ip_range_whitelist`
exception for NAS's tailnet IP was removed and Synapse's default blocklist is
fully intact. Existing private runtime extra settings were not inspected; ensure
they do not set their own `ip_range_whitelist`.

Element X's diagnostic loopback sends directly from the phone to the push gateway;
real message notifications are sent by Synapse. A successful loopback alone does
not prove Synapse delivery works. The registered push URL keeps the same
hostname, so existing Element X pushers need no re-registration. External
homeservers can now reach this gateway too, subject to the same `up*` rules.

## Operator-owned secret setup

The `phone` account already exists; this change adds no secret. For a new
password, choose a strong unique password and save it in your password manager.
Generate its bcrypt hash locally using ntfy's interactive command (do not use an
online hash generator):

```sh
nix shell nixpkgs#ntfy-sh -c ntfy user hash
```

The agent does not run this command, see the password/hash, or inspect private
secret files. The private `secrets/nas.yaml` holds this structure:

```yaml
ntfy:
  auth-env: |
    NTFY_AUTH_USERS='phone:REPLACE_WITH_BCRYPT_HASH:user'
```

The placeholder is not a usable hash. Preserve all `$` characters from the hash;
the single quotes belong in the environment file. The plaintext password does
not go into the environment file or the Nix store. The secret is root-owned,
mode `0400`; changes restart `ntfy-sh.service`.

Operator command:

```sh
ssh nas 'cd /home/beau/sops-secrets && sops secrets/nas.yaml'
```

Commit/push the private secret change, then update only its input here:

```sh
nix flake update sopsSecrets
```

No bot token, Matrix account or certificate secret is required. Existing NAS
Cloudflare ACME/DDNS credentials are reused. See [secrets.md](./secrets.md).

## Phone setup

Tailscale is not required. Existing setups keep working once the public record
resolves (DNS TTL 60s).

1. Confirm `https://ntfy.bepis.lol/v1/health` returns `{"healthy":true}` with a
   valid HTTPS certificate; never disable certificate verification. The site root
   no longer serves a web app.
2. Install the ntfy Android app, preferably its F-Droid build for a Firebase-free
   distributor. The Play build also uses direct connections for self-hosted servers.
3. In ntfy, use **Settings → Manage Users → Add New User** to enter
   `https://ntfy.bepis.lol` and the `phone` username/password.
   Select this URL as the **UnifiedPush server** in ntfy's settings;
   adding a custom subscription alone does not select the distributor server.
4. Allow ntfy notifications, background data and unrestricted battery usage.
   Keep its instant-delivery/background subscription service enabled.
5. Subscribe to `test` on this server. Publish a test message using ntfy's app,
   or from any terminal (curl prompts for the password):

   ```sh
   curl --fail-with-body --user phone \
     --data 'ntfy custom notification test' https://ntfy.bepis.lol/test
   ```

6. Select ntfy/UnifiedPush in Element X's notification push-provider settings.
   Element X should create its own generated `up...` subscription; do not invent
   that topic manually. Verify its selected provider is no longer Firebase.
7. Rerun Element X's notification tests, then send a real Matrix message from
   another account/device while the phone is locked. Test Wi-Fi, mobile data
   with Tailscale disconnected, and a switch between them.

## Deployment acceptance and rollback

Evaluation-only checks before the operator's build:

```sh
nix eval --json .#nixosConfigurations.nas.config.services.ntfy-sh.settings
nix eval --json .#nixosConfigurations.nas.config.services.cloudflare-dyndns.domains
nix eval --raw .#nixosConfigurations.nas.config.system.build.toplevel.drvPath
```

Deploy NAS using the normal workflow, then check:

- `systemctl status ntfy-sh.service` and its journal; no secret material in logs.
- Public DNS for `ntfy.bepis.lol` returns NAS's WAN IP, grey-cloud (DNS-only).
- From an off-tailnet connection (mobile data, Tailscale off): HTTPS works with a
  valid certificate and `/v1/health` is healthy; `/` serves no web app.
- From NAS itself: `curl -sS https://ntfy.bepis.lol/v1/health` succeeds, proving
  hairpin NAT and DNS for Synapse.
- Anonymous access to `/test/json?poll=1` and publishing to `/test` returns 401/403,
  both on and off the tailnet.
- Authenticated `phone` access to other custom topics is denied.
- Anonymous reading of an actual generated `up...` topic is denied; legitimate
  anonymous UnifiedPush delivery is accepted. Never disclose its endpoint.
- Both Element X loopback and real Synapse notifications pass, including locked
  screen delivery with Tailscale disconnected and recovery after a network
  change/service restart.
- Other NAS public/private websites and existing Firebase pushers still work.

Do not claim live acceptance from evaluation alone. If Synapse cannot reach the
public address from NAS (hairpin NAT unavailable), the fallback is a NAS-local
DNS record for this name pointing at NAS's tailnet IP **plus** restoring the
Synapse `/32` exception; `hostedServices` has no option for that split.

For rollback to tailnet-only, set `tailnet = true` and restore the Synapse `/32`
`ip_range_whitelist` exception from git history, then deploy NAS; the DDNS record
must also be removed from Cloudflare if the DDNS service does not delete it. To
remove ntfy entirely, first select Firebase again in Element X, then remove the
module/import and deploy NAS. Retain the database unless explicitly choosing to
erase it; clearing data loses cached messages/accounts. Add separate publisher
credentials and narrow topic ACLs before introducing automated alerts; do not
reuse the phone password in system scripts.

## Sources

- [ntfy authentication, UnifiedPush ACLs and rate limiting](https://docs.ntfy.sh/config/)
- [ntfy Android and instant delivery](https://docs.ntfy.sh/subscribe/phone/)
- [Synapse configuration](https://element-hq.github.io/synapse/latest/usage/configuration/config_documentation.html#ip_range_whitelist)
- [Synapse HTTP pusher](https://github.com/element-hq/synapse/blob/develop/synapse/push/httppusher.py)
- [Element X loopback implementation](https://github.com/element-hq/element-x-android/blob/develop/libraries/push/impl/src/main/kotlin/io/element/android/libraries/push/impl/test/TestPush.kt)
