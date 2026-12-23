# Grill T3 Code + Pi trial

Status: implemented and evaluated (2026-11-29), not built or activated. Runs
alongside the [DSH trial](./dsh-agent-trial.md), which stays unchanged apart from
the shared slice and the rc.5 bump. Notifications, multi-host, a GitHub API token
and Orca are out of scope.

## Architecture and scope

- [T3 Code](https://github.com/pingdotgg/t3code) is a control plane: its server
  owns threads, terminals, Git and state, and drives **Pi** as the only agent.
  Pi does the model work. Both come from the same `nix-ai-tools` pin as DSH
  (t3code 0.1.13, pi 1.7.0); `nix flake update nix-ai-tools` upgrades all three.
  T3 is built with `providerPackages = [ pi ]`: T3 launches Pi for
  chats. The separately pinned Claude Code CLI serves Pi's `pi-claude-code`
  subscription extension and a locked native `claudeAgent` instance used for
  text generation and usage display (see Policy below).
- Modules: `modules/services/t3/{main,grill,nas}.nix`. Only grill sets
  `services.t3Trial.enable`; it asserts `services.dshTrial.enable` because it
  reuses DSH's identity, NFS guard, Git signer and slice.
- Unit `t3-agent.service` runs `t3 serve --host <grill tailIP> --port 3773
  --base-dir /var/lib/dsh-agent/t3` at boot with restart-on-failure.

## Identity and isolation

T3 runs as **`dsh-agent`** (group `agent-workspace`, UMask 0007), the same
autonomous identity as DSH. A full T3 session equals a shell as that user, so the
two trials can read each other's state and credentials; this is accepted.
Separate per service:

| | DSH | T3 |
|---|---|---|
| State | `/var/lib/dsh-agent/{home,dsh}` | `/var/lib/dsh-agent/{t3,t3-home,pi,claude-code}` |
| Runtime dir | `/run/dsh-agent` (+ `/run/user` alias) | `/run/t3-agent` (+ `/run/user` alias, needed by LibreOffice) |
| Root tree | `/run/dsh-agent-roots/…` | `/run/t3-agent-roots/…` |
| Log | `service.log` | `t3-service.log` (private; weekly copytruncate) |
| Port / guard | 3080, `inet dsh_backend` | 3773, `inet t3_backend` |

The filesystem view, mounts, capabilities and NFS rules match DSH (see its spec):
writable `/agent` (including shared mocks) and `/var/lib/dsh-agent`; read-only store,
daemon socket, resolver and GPU paths; no `/home`, `/root`, host secrets, Docker
or display sockets. The `meta skuid` NFS/RPC egress rule already covers T3
because it matches the UID. **One deliberate difference:** `RestrictNamespaces`
is off for T3 so its headless Chromium keeps its own sandbox. The threat model
here is accidental access to operator secrets, not kernel exposure; DSH keeps
namespaces blocked. `AF_NETLINK` is also allowed for interface discovery.

Both units run in **`agents.slice`**: MemoryHigh 85%, MemoryMax 90%, CPU/IO
weight 50 for the two agents together; TasksMax 4096 per unit.

## Nix-owned policy and config

`/etc/t3code/policy.json` (bind-mounted) is T3's managed policy. It loads at
startup and **unknown keys or invalid values stop the server**, so check the log
after upgrades. It locks or sets:

- Providers: only the `pi` driver, its instance enabled and locked, binary pinned
  to the store path, with `PI_CODING_AGENT_DIR` and `PI_SKIP_VERSION_CHECK`.
- `maxRuntimeMode` and `defaultRuntimeMode` full access (locked); this also makes
  provider launch settings admin-owned. Permissions are not a sandbox.
- Off: T3 Connect, telemetry, webhooks, browser cookie import, agent feedback,
  provider update checks; update mode `off` (Nix owns versions). Clients:
  `local-browser` and `remote` (the NAS proxy).
- Defaults (unlocked): new threads use Pi's default model, start in a new
  worktree (`defaultThreadEnvMode = worktree`; pick "Current checkout" per thread
  for quick edits), and T3-created worktrees go to
  `/agent/.t3-worktrees`. Text generation (titles, commit messages) uses a native, locked `claudeAgent`
  instance (pinned Claude Code CLI, `CLAUDE_CONFIG_DIR` = the shared
  `claude-code` dir) pinned to `claude-haiku-5-5`. Pi cannot do it: T3 runs Pi
  text generation with `--no-extensions`, so the `pi-claude-code` models are
  missing and titles timed out. The same instance lets T3 show Claude
  subscription usage.

Environment also sets `DO_NOT_TRACK=1` and `T3CODE_TELEMETRY_ENABLED=false`.

Pi's agent directory `/var/lib/dsh-agent/pi` stays writable (`models-store.json`,
locks, sessions). Claude Code's separate `/var/lib/dsh-agent/claude-code`
directory is `0700 dsh-agent:dsh-agent` and contains its subscription login.
Read-only binds over Pi's directory:

- `models.json`: the grill llama.cpp provider only (no LiteLLM), built by the same
  `modules/cli/pi-harness/local-llm-provider.nix` as the operator's Pi.
- `settings.json`: `defaultProvider = claude-code`, model `default`,
  `defaultProjectTrust = always` (all of `/agent` is trusted, matching direnv
  and Git), analytics off, and the extensions in `piExtensions`: the
  source-pinned `pi-claude-code`, `pi-web-access` and `pi-bg-bash` (see below).
  Add future Pi plugins to that list as pinned store paths, never via `pi install`.
  `defaultTools = ["+codemode"]` with `codemode.mode = on` enables Pi's
  built-in `codemode` tool beside the normal tools; it works through
  `pi-claude-code` (tested with `pi -p --tools +codemode`) and cuts the
  per-tool-round Claude Code restarts and replays.
  Pi tolerates a read-only settings file; T3 model switches don't persist to it.
- `AGENTS.md`: environment rules (no sudo, shared `/agent`, mock SecretSpec,
  `nix develop`, Git hosts, no GitHub API token, web search, background jobs,
  running missing programs through `nix shell`, when to use codemode).
- `skills/`: the pinned agent-workshop skills, as for DSH.
- `web-search.json`: config for `pi-web-access` (below).

### Background jobs (`pi-bg-bash`)

`packages/pi-bg-bash.nix` pins the published npm tarball (0.8.0, no
dependencies). It replaces Pi's `bash` tool with the same tool plus
`background: true`, and wakes the agent with the exit code and last output.
Review the source before changing the version: it runs every shell command.

T3 releases an idle Pi session 30 minutes after its last turn and does not know
about extension jobs, so a longer job dies unreported (pingdotgg/t3code#24187,
closed as not planned). `AGENTS.md` sends those to `delegate_task`.

### Web search (`pi-web-access`)

`packages/pi-web-access.nix` vendors the plugin's runtime npm dependencies at
the v0.48.0 tag (`buildNpmPackage`, no build step; Pi transpiles `index.ts`
with jiti and supplies `@earendil-works/*` and `typebox`). Upgrade by bumping
`version` and both hashes. It adds `web_search`, `fetch_content` and
`get_search_content`.

- Search uses only the tailnet SearXNG at `https://search.bepis.lol`
  (`modules/hosted-services/searxng/nas.nix`): `webSearch.allowedProviders =
  ["searxng"]`, so no keyless third-party fallback (Exa, DuckDuckGo).
  `ssrf.allowRanges = ["100.64.0.0/10"]` admits the tailnet address.
- Raw results by default (`workflow = "none"`). An agent passes
  `workflow: "auto-summary"` for a summary, written by
  `claude-code/claude-haiku-5-5`; `fetch_content` answer mode uses the same
  model. With `summaryModel` set there is no fallback model: if Haiku is not in
  Pi's model store the plugin returns a deterministic summary and the reason.
- `fetch_content` fetches pages directly from grill first. When plain HTTP and
  Readability return nothing (JavaScript-rendered pages), it falls back to the
  self-hosted Crawl4AI below. Third-party hosted fetchers (Jina etc.) stay off
  (`fetchRouting.allowRemoteHostedProviders` unset), so sites that block bots
  still return 403. GitHub URLs are cloned to a temporary directory.

### Page rendering (`crawl4ai`)

`modules/hosted-services/crawl4ai/nas.nix` runs Crawl4AI 0.9.6 on NAS in a
rootful podman container, pinned by multi-arch digest, behind nginx at
`https://crawl.bepis.lol` (tailnet only). The token `crawl4ai/api-token` is one
value declared in both NAS's and grill's sops files. NAS passes it to the
container through a sops template; grill delivers it to `t3-agent` as the
systemd credential `crawl4ai-api-token`, and `web-search.json` carries
`crawl4aiApiToken = "!cat <credential>"`, so it never enters the Nix store. The
configuration is only added where grill declares the secret
(`modules/hosted-services/crawl4ai/grill.nix`).

The server fetches whatever URL an agent gives it from inside NAS's network, so
three layers limit the damage, none of which is trusted alone:

- **Exposure:** nginx forwards only `POST /md` and `GET /health`; every other
  path returns 404, so `/crawl`, `/llm`, `/execute_js`, the monitor and the
  playground are unreachable even with a token. Hooks, deep crawl and
  `/execute_js` are off in the image unless their environment switches are set,
  and the module sets none. The container port is published on `127.0.0.1` only.
- **Network:** the container sits alone on a podman bridge (`podman-c4ai`,
  `10.89.77.0/24`, DNS disabled; it resolves through 1.1.1.1 and 9.9.9.9). A raw
  table chain drops everything leaving it for private, loopback, link-local,
  tailnet (`100.64.0.0/10`) and multicast ranges, and INPUT drops new TCP and
  all UDP from it to the host, so it reaches neither the LAN, the tailnet,
  other containers nor NAS's own services. The rules are iptables commands and
  an assertion requires the iptables firewall backend.
- **Resources:** 3 GiB memory, 2 CPUs, 2048 pids, all capabilities dropped,
  `no-new-privileges`, 1 GiB shared memory for Chromium. Chromium runs with
  `--no-sandbox` inside the container (upstream's default).

**Operator steps:** create `crawl4ai/api-token` in both `nas.yaml` and
`grill.yaml` with the same value (`openssl rand -hex 32`). Upgrade by bumping
the tag and digest together after reading upstream's security advisories.
Removing `crawl4ai/api-token` from grill, or the `crawl4ai/grill.nix` import,
returns agents to plain HTTP fetching.
- Browser cookies and the curator browser are off (headless service).

The local LLM key is the **existing** `pi/local_llm_api` secret, delivered with
`LoadCredential` to `/run/credentials/t3-agent.service/local-llm-api-key` and read
by Pi via `!cat`. The SOPS file stays owned by beau; any code running as the
agent can read the credential while the unit runs.

## Access, pairing and model login

`https://t3.bepis.lol/`, **tailnet only**:

```text
Tailnet browser/app -> NAS nginx (t3.bepis.lol) -> grill tailIP:3773 -> T3
```

NAS registers a `hostedServices` entry with `tailnet = true` and WebSockets. The
vhost keeps the recommended proxy headers (T3 derives https URLs from
`X-Forwarded-Proto` and requires Origin to match Host), disables access/error
logs (pairing links carry tokens) and raises timeouts to 3600s. Unlike DSH there
is no cookie rewriting or 401 retry page. Grill's `t3-backend-guard` admits port
3773 only on tailscale0 from NAS's tailnet IPv4, plus loopback from the
`dsh-agent` uid: T3 hands its Pi children the tailIP as the orchestration MCP
endpoint (`delegate_task`, `task_status`, ...), and those requests arrive on
`lo`. Without that rule the Pi bridge times out and no T3 tools appear.

Pair each device (browser, phone app, desktop app) once. On grill:

```sh
t3-grill-pair "phone"   # re-execs via sudo; runs as dsh-agent
```

It prints a one-time `https://t3.bepis.lol/pair#token=…` link (15 minute TTL) to
the terminal only. Treat it as a password. Sessions unused for 30 days need
re-pairing; revoke under Settings → Sharing & access. The server also prints a
startup token into the private `t3-service.log`.

Claude: in a T3 terminal run `claude auth login` (use its headless/device-code
flow when needed). Credentials stay in `/var/lib/dsh-agent/claude-code`, not
Pi's `auth.json`. Then run Pi's `/claude-code-status`; the default
`claude-code/default` model routes requests through the installed official
Claude Code CLI. The local Qwen model remains selectable in the T3 model picker.
Keep Anthropic **extra usage disabled** as a cost guard and check the account
usage view after a small turn; this experimental adapter's subscription billing
behaviour can change.

## Projects and worktrees

Each repository is checked out directly at `/agent/<group>/<repo>` (the default
branch, kept clean) and T3 owns every task worktree. Add projects in the UI by
that path (no automatic registration). T3 names the worktree folder after the
project folder, so the flat path is required: `…/<repo>/main` would put every
repository under `.t3-worktrees/main/`.

New threads start in a new worktree on their own branch, created by T3 at
`/agent/.t3-worktrees/<repo>/<branch>-<hash>`. These sync like the rest of
`/agent`. Worktrees of one repo group into a single sidebar project by Git
remote. Merge a finished branch into the default branch from the project
checkout and push; then archive the thread and remove its worktree (and
branch) in T3. There is no automatic pruning.

## Evidence and acceptance gate

Evaluation-only checks (no private fleet secrets in the fixture):

```sh
nix eval --impure --json --file tests/dsh-trial.nix     # DSH + T3 wiring
nix eval --raw .#nixosConfigurations.grill.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.nas.config.system.build.toplevel.drvPath
```

Operator builds, in order (stop at the first failure):

```sh
nix build --impure --file tests/dsh-smoke.nix --no-link   # DSH rc.5 + codex-oauth patch
nix build --impure --file tests/t3-smoke.nix --no-link    # T3 policy, mounts, pairing
just deploy nas
sudo nixos-rebuild switch --flake .#grill
```

The T3 VM test boots the real package under the restricted unit with fresh
state. It checks that the policy is accepted (the port opens), the read-only
mounts, the slice, user namespaces, the Pi config and skills, and the pairing
helper output, then restarts the service. It has no Internet, NAS, GPU, local
LLM or Anthropic account.

After activation, record:

1. `systemctl status t3-agent`; the policy is accepted and there are no secrets
   in the journal.
2. Pair a desktop browser and the phone app via `t3-grill-pair`. Off-tailnet
   access to `t3.bepis.lol` and direct access to grill:3773 from other peers are
   refused.
3. In a T3 terminal run `claude auth login`, then Pi `/claude-code-status`; a
   `claude-code/default` thread runs `pwd` in an `/agent` project. Restart
   `t3-agent` and run another turn without signing in again.
4. A local-Qwen turn (wakes llama.cpp on demand).
5. `ssh -T git@github.com` from a T3 terminal uses the shared signer.
6. T3's browser opens a page (Chromium sandbox on), and a T3 worktree lands in
   `/agent/.t3-worktrees` with `agent-workspace` group access.
7. DSH still works at `dsg.bepis.lol` after the rc.5 bump and slice change.

## Rollback

Set `services.t3Trial.enable = false` on grill (or revert the branch) and
redeploy NAS and grill. State stays in `/var/lib/dsh-agent/{t3,t3-home,pi}` and
`t3-service.log`; remove it manually only if discarding the trial. The shared
slice and DSH rc.5 are separate decisions: revert `flake.lock` to return DSH to rc.4.

## Unverified

- The policy has not been run through `t3 policy check`; the VM test is the first
  real validation.
- Whether T3 needs network at startup (it fetches a model manifest from GitHub).
- Exact Claude subscription billing through the experimental Pi extension
  (operator-checked after a small turn).

## Sources

- [T3 managed policy](https://github.com/pingdotgg/t3code/blob/v0.1.13/docs/user/managed-policy.md),
  [remote access](https://github.com/pingdotgg/t3code/blob/v0.1.13/docs/user/remote-access.md),
  [Pi provider](https://github.com/pingdotgg/t3code/blob/v0.1.13/docs/user/providers-pi.md)
- [Pi settings](https://github.com/earendil-works/pi/blob/v1.7.0/packages/coding-agent/docs/settings.md),
  [security/trust](https://github.com/earendil-works/pi/blob/v1.7.0/packages/coding-agent/docs/security.md),
  [pi-claude-code](https://github.com/earendil-works/pi-claude-code)
