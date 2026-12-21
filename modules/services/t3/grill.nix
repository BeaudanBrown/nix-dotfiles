{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.t3Trial;
  port = toString cfg.port;
  nasIP = config.hostSpecs.nas.tailIP;
  gitAgentDir = "/run/dsh-git-agent";
in
{
  services.t3Trial = {
    enable = true;
    listenAddress = config.hostSpec.tailIP;
    # Trial: models served from an M3 GPU job while it runs.
    hpcRouter.enable = true;
  };

  # Same pinned, GitHub/Forgejo-only signer socket as DSH (one shared identity).
  systemd.services.t3-agent = {
    wants = [ "tailscaled.service" ];
    environment.SSH_AUTH_SOCK = config.systemd.services.dsh-agent.environment.SSH_AUTH_SOCK;
    serviceConfig.BindReadOnlyPaths = [ gitAgentDir ];
    after = [
      "tailscaled.service"
      "dsh-git-agent.socket"
      "t3-backend-guard.service"
    ];
    requires = [
      "t3-backend-guard.service"
      "dsh-git-agent.socket"
    ];
  };

  # tailscale0 is otherwise trusted: admit the backend only from NAS's ingress.
  # T3 advertises its tailIP to its own Pi children as the orchestration MCP
  # endpoint (delegate_task etc.); those requests arrive on lo, so admit
  # loopback only from the agent identity (T3 still requires its bearer token).
  systemd.services.t3-backend-guard = {
    before = [ "t3-agent.service" ];
    path = [
      pkgs.nftables
      pkgs.coreutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      nft list table inet t3_backend >/dev/null 2>&1 || nft add table inet t3_backend
      uid=$(id -u dsh-agent)
      nft -f - <<EOF
      flush table inet t3_backend
      add chain inet t3_backend output { type filter hook output priority -10; policy accept; }
      add rule inet t3_backend output oifname "lo" tcp dport ${port} meta skuid != $uid reject
      add chain inet t3_backend input { type filter hook input priority -10; policy accept; }
      add rule inet t3_backend input iifname "lo" tcp dport ${port} accept
      add rule inet t3_backend input tcp dport ${port} iifname != "tailscale0" drop
      add rule inet t3_backend input meta nfproto ipv6 tcp dport ${port} drop
      add rule inet t3_backend input tcp dport ${port} ip saddr != ${nasIP} drop
      EOF
    '';
  };

  assertions = [
    {
      assertion = lib.hasPrefix "${gitAgentDir}/" config.systemd.services.dsh-agent.environment.SSH_AUTH_SOCK;
      message = "T3 reuses the DSH Git signer socket under ${gitAgentDir}.";
    }
  ];
}
