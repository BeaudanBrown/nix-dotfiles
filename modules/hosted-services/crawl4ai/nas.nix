{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = "crawl.bepis.lol";
  portKey = "crawl4ai";
  network = "crawl4ai";
  secretName = "crawl4ai/api-token";

  # Dedicated bridge with a fixed name and subnet: the host rules below match
  # them. The "podman" prefix keeps the interface under the podman module's
  # wildcard firewall rules.
  bridge = "podman-c4ai";
  subnet = "10.89.77.0/24";

  upstream = "http://127.0.0.1:${toString config.custom.ports.assigned.${portKey}}";

  # Crawl4AI fetches whatever URL an agent hands it, from inside this host's
  # network. Its own SSRF blocklist is the first defence; this is the second:
  # nothing leaving the bridge may reach a private, loopback, link-local,
  # tailnet or multicast address, so the container cannot touch the LAN,
  # the tailnet, other containers or the host's own services.
  blockedRanges = [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10"
    "127.0.0.0/8"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.0.0.0/24"
    "192.168.0.0/16"
    "198.18.0.0/15"
    "224.0.0.0/3"
  ];
  egressChain = "c4ai-egress";

  # The raw table runs before netavark's own FORWARD rules, so their accept
  # rules cannot override these drops whatever order they are inserted in.
  firewallStart = ''
    iptables -w -t raw -N ${egressChain} 2>/dev/null || true
    iptables -w -t raw -F ${egressChain}
    # Replies to nginx (via the bridge gateway) stay inside the subnet.
    iptables -w -t raw -A ${egressChain} -d ${subnet} -j RETURN
    ${lib.concatMapStringsSep "\n" (
      range: "iptables -w -t raw -A ${egressChain} -d ${range} -j DROP"
    ) blockedRanges}
    iptables -w -t raw -A ${egressChain} -j RETURN
    iptables -w -t raw -D PREROUTING -i ${bridge} -j ${egressChain} 2>/dev/null || true
    iptables -w -t raw -I PREROUTING 1 -i ${bridge} -j ${egressChain}

    # The subnet RETURN above also covers the bridge gateway, which is this
    # host. The container must never open connections to the host itself: drop
    # new TCP (SYN without ACK) and all UDP arriving from the bridge. Replies
    # to nginx are SYN-ACK or later segments, so they are unaffected.
    iptables -w -D INPUT -i ${bridge} -p tcp --syn -j DROP 2>/dev/null || true
    iptables -w -D INPUT -i ${bridge} -p udp -j DROP 2>/dev/null || true
    iptables -w -I INPUT 1 -i ${bridge} -p udp -j DROP
    iptables -w -I INPUT 1 -i ${bridge} -p tcp --syn -j DROP
  '';
  firewallStop = ''
    iptables -w -D INPUT -i ${bridge} -p tcp --syn -j DROP 2>/dev/null || true
    iptables -w -D INPUT -i ${bridge} -p udp -j DROP 2>/dev/null || true
    iptables -w -t raw -D PREROUTING -i ${bridge} -j ${egressChain} 2>/dev/null || true
    iptables -w -t raw -F ${egressChain} 2>/dev/null || true
    iptables -w -t raw -X ${egressChain} 2>/dev/null || true
  '';
in
{
  custom.ports.requests = [ { key = portKey; } ];

  # Tailnet only: used by agents (pi-web-access `fetch_content`), not public.
  hostedServices = [
    {
      inherit domain;
      tailnet = true;
      upstreamHost = "127.0.0.1";
      upstreamPort = toString config.custom.ports.assigned.${portKey};
    }
  ];

  # pi-web-access only calls POST /md. Everything else the server offers
  # (/crawl, /llm, /execute_js, /monitor, artifacts, the playground) stays
  # unreachable even with a valid token.
  services.nginx.virtualHosts.${domain}.locations = {
    "/" = {
      proxyPass = lib.mkForce null;
      return = "404";
    };
    "= /health".proxyPass = upstream;
    "= /md" = {
      proxyPass = upstream;
      extraConfig = ''
        limit_except POST { deny all; }
        client_max_body_size 64k;
        proxy_read_timeout 330s;
        proxy_send_timeout 60s;
      '';
    };
  };

  assertions = [
    {
      assertion = config.networking.firewall.enable && config.networking.firewall.backend == "iptables";
      message = "The Crawl4AI egress rules are written for the iptables firewall backend.";
    }
  ];

  networking.firewall.extraCommands = firewallStart;
  networking.firewall.extraStopCommands = firewallStop;

  sops.secrets.${secretName} = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    mode = "0400";
  };

  sops.templates."crawl4ai.env" = {
    mode = "0400";
    restartUnits = [ "podman-crawl4ai.service" ];
    content = ''
      CRAWL4AI_API_TOKEN=${config.sops.placeholder.${secretName}}
    '';
  };

  systemd.services = {
    crawl4ai-network = {
      description = "Create the isolated Crawl4AI container network";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [ config.virtualisation.podman.package ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      # DNS is disabled on the network: the container resolves through the
      # public resolvers below, so it never needs to reach the bridge gateway.
      script = ''
        podman network exists ${network} || podman network create \
          --disable-dns --subnet ${subnet} --interface-name ${bridge} ${network}
      '';
    };

    podman-crawl4ai = {
      after = [
        "crawl4ai-network.service"
        "firewall.service"
      ];
      requires = [ "crawl4ai-network.service" ];
    };
  };

  virtualisation.podman.enable = true;

  virtualisation.oci-containers.containers.crawl4ai = {
    # Crawl4AI 0.9.6, pinned to the upstream multi-architecture manifest list.
    # 0.9.x requires the token and binds loopback inside the container without
    # it; hooks, deep crawl and /execute_js stay off because their environment
    # switches are deliberately not set.
    image = "docker.io/unclecode/crawl4ai:0.9.6@sha256:4603d7c4d69769673dfa1214fa9abbcac2a874d4d9af07d784782af528b65c68";
    pull = "missing";
    autoStart = true;
    networks = [ network ];
    environmentFiles = [ config.sops.templates."crawl4ai.env".path ];
    ports = [ "127.0.0.1:${toString config.custom.ports.assigned.${portKey}}:11235" ];
    extraOptions = [
      "--shm-size=1g"
      "--memory=3g"
      "--cpus=2"
      # Chromium threads count against the limit.
      "--pids-limit=2048"
      "--cap-drop=ALL"
      "--security-opt=no-new-privileges"
      "--dns=1.1.1.1"
      "--dns=9.9.9.9"
    ];
  };
}
