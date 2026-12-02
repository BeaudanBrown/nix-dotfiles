{ config, lib, pkgs, ... }:
let
  # Stock libgit2 1.9.7 treats /agent/* as a literal path rather than a prefix.
  # Remove this scoped backport and the two package overrides once the pinned
  # libgit2 includes upstream PR #7265; retain the operator's trust rules.
  workspaceNix = pkgs.nix.overrideScope (_: _: {
    libgit2 = pkgs.libgit2.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./libgit2-safe-directory-prefix.patch ];
    });
  });
in
{
  # Shared project data only. Harness state, credentials and live databases
  # belong outside this tree. Replication deliberately has no writer lock.
  users.groups.agent-workspace = { };
  users.groups.dsh-agent = { };
  users.users = {
    dsh-agent = {
      isSystemUser = true;
      group = "dsh-agent";
      extraGroups = [ "agent-workspace" ];
      home = "/var/lib/dsh-agent";
      createHome = false;
    };
  }
  //
    lib.genAttrs
      (lib.unique [
        config.hostSpec.username
        config.services.syncthing.user
      ])
      (_: {
        extraGroups = [ "agent-workspace" ];
      });

  # This workspace is intentionally shared with the agent and sync peers. Keep
  # the exception in the operator's protected Git config, not root's or other users'.
  # Git reads this alongside ~/.gitconfig, so existing personal entries still work.
  hm.primary.xdg.configFile."git/config".text = ''
    [safe]
      directory = /agent/*
  '';

  # Every workspace writer can change .envrc. direnv matches a literal string
  # prefix, so the trailing slash excludes siblings such as /agent-other.
  hm.primary.programs.direnv.config.whitelist.prefix = lib.mkAfter [ "/agent/" ];
  # nix-direnv prefers nix on PATH; use the same package for its built-in fallback.
  nix.package = workspaceNix;
  hm.primary.programs.direnv.nix-direnv.package = pkgs.nix-direnv.override { nix = workspaceNix; };

  systemd.tmpfiles.rules = [
    "d /agent 2770 ${config.services.syncthing.user} agent-workspace - -"
    "a /agent - - - - u::rwx,g::rwx,m::rwx,o::---,d:u::rwx,d:g::rwx,d:m::rwx,d:o::---"
    # Synthetic values only: this directory replicates to all workspace peers.
    "d /agent/mocks 2770 ${config.services.syncthing.user} agent-workspace - -"
  ];

  # Group database changes alone need not restart an existing daemon. Put the
  # shared group in both units so activation refreshes their credentials.
  systemd.services.syncthing.serviceConfig.SupplementaryGroups = [ "agent-workspace" ];
  systemd.services.syncthing-init.serviceConfig.SupplementaryGroups = [ "agent-workspace" ];

  services.syncthing.settings.folders.agent-workspace = {
    id = "agent-workspace-v1";
    path = "/agent";
    type = "sendreceive";
    devices = [
      "server"
      "grill"
      "t480"
      "laptop"
    ];
    ignorePerms = true;
    # Deliberately NOT the existing documents folder's broad ignore policy:
    # Git, untracked files, conflict files and data are retained. Only
    # regenerable toolchain caches are excluded: with T3 creating a worktree per
    # thread, each one would otherwise replicate gigabytes of build output.
    ignorePatterns = [
      # Toolchain caches, in every project (none are tracked by any project).
      "(?d)**/.devenv*"
      "(?d)**/.direnv"
      "(?d)**/dist-newstyle"
      "(?d)**/.ghci"
      "(?d)**/*.o"
      "(?d)**/*.dyn_o"
      "(?d)**/*.hi"
      "(?d)**/*.dyn_hi"
      # ihp-roster only: generated build and output trees, plus the generated
      # session key. Paths are anchored, so other projects' build/ and output/
      # (data, reports) keep syncing. T3 worktrees live under /.t3-worktrees.
      "(?d)/personal/ihp-roster/build"
      "(?d)/personal/ihp-roster/output"
      "(?d)/personal/ihp-roster/Config/client_session_key.aes"
      "(?d)/.t3-worktrees/ihp-roster/*/build"
      "(?d)/.t3-worktrees/ihp-roster/*/output"
      "(?d)/.t3-worktrees/ihp-roster/*/Config/client_session_key.aes"
      "(?d)**/node_modules"
      "(?d)**/.venv"
      "(?d)**/__pycache__"
      "(?d)**/.pytest_cache"
      "(?d)**/.mypy_cache"
      "(?d)**/.ruff_cache"
      # Throwaway agent-page output; each host keeps its own.
      "(?d)/.agent-pages"
    ];
  };

  assertions = [
    {
      assertion = config.services.syncthing.enable;
      message = "The main-root agent workspace requires the existing Syncthing service.";
    }
    {
      assertion =
        !(lib.elem "wheel" config.users.users.dsh-agent.extraGroups)
        && !(lib.elem "docker" config.users.users.dsh-agent.extraGroups);
      message = "The development agent must not inherit wheel or Docker authority.";
    }
  ];
}
