# Authentik staged-upgrade research

## Scope

NAS currently runs an Authentik database last migrated by `2026.2.2`, while the
locked `authentik-nix` dependency resolves to Authentik `2026.8.7`. This note
records the supported upgrade path for this flake-based deployment.

## Findings

- Authentik does not support skipping major release lines. Its upgrade guide
  requires moving sequentially and recommends the latest patch of each release
  line. The supported path from `2026.2` to `2026.8` is therefore
  **`2026.2.2` -> `2026.5.6` -> `2026.8.7`**.
- The `authentik-nix` repository publishes versioned tags. Its remote tags
  include `version/2026.5.6` and `version/2026.8.7`; the former resolves to
  commit `572314712559bca245437e70c733ff83fc6cb5db`.
- Upgrades must include Authentik and any deployed outposts together. Back up
  PostgreSQL before migration: Authentik does not support database downgrades.
- Before the `2026.8` stage, confirm the Authentik environment declares every
  reverse-proxy source in `AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS`; the 2026.8
  release restricts forwarded headers to trusted proxies.

## Golden path for this repository

1. Keep the currently working `flake.lock` in Git so each migration point is
   recoverable. Do not try to activate the already-built `2026.8.7` system or
   force it past Authentik's migration failure.
2. Take and verify an application-consistent PostgreSQL backup using the
   existing operational procedure.
3. Temporarily pin the `authentik-nix` input in `flake.nix` to the intermediate
   tag:

   ```nix
   authentik-nix.url = "github:nix-community/authentik-nix/version/2026.5.6";
   ```

   Regenerate the lock file, evaluate/build the NAS configuration, and activate
   it once. Wait for `authentik-migrate.service` to succeed, then verify the
   Authentik worker, public endpoint, and Forgejo OIDC discovery. Commit this
   migration point.
4. Check the 2026.8 trusted-proxy setting without exposing the environment
   secret. Add the required CIDRs through the repository's approved secret
   workflow if it is absent.
5. Change the input to `version/2026.8.7`, update the lock file, and repeat the
   evaluation, activation, migration, and service verification. Commit the
   final migration point.
6. Keep Authentik version-pinned rather than tracking the input's default
   branch. Advance it intentionally through its documented major-release path.

## Sources

- Authentik, [Upgrade authentik](https://docs.goauthentik.io/install-config/upgrade/)
- Authentik, [2026.5 release notes](https://docs.goauthentik.io/releases/2026.5/)
- Authentik, [2026.8 release notes](https://docs.goauthentik.io/releases/2026.8/)
- `nix-community/authentik-nix` version tags, verified with:
  `git ls-remote --tags https://github.com/nix-community/authentik-nix.git`
