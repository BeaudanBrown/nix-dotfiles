{
  config,
  lib,
  ...
}:
let
  domain = "ntfy.bepis.lol";
  portKey = "ntfy";
in
{
  custom.ports.requests = [ { key = portKey; } ];
  hostedServices = [
    {
      inherit domain;
      # Public so the phone keeps receiving pushes when Tailscale disconnects.
      # Public DDNS (DNS-only) replaces the tailnet split-DNS record, so tailnet
      # clients and Synapse on NAS also use the public address (router hairpin).
      tailnet = false;
      upstreamHost = "127.0.0.1";
      upstreamPort = toString config.custom.ports.assigned.${portKey};
      webSockets = true;
    }
  ];

  # Deliver streaming subscription responses immediately through the shared proxy.
  services.nginx.virtualHosts.${domain}.locations."/".extraConfig = ''
    proxy_buffering off;
  '';

  services.ntfy-sh = {
    enable = true;
    environmentFile = config.sops.secrets."ntfy/auth-env".path;
    settings = {
      base-url = "https://${domain}";
      listen-http = "127.0.0.1:${toString config.custom.ports.assigned.${portKey}}";
      behind-proxy = true;
      auth-default-access = "deny-all";
      auth-access = [
        # UnifiedPush application servers cannot authenticate to the distributor.
        # Anyone on the internet may publish to a generated up* topic it knows;
        # anonymous subscriptions are denied.
        "*:up*:write-only"
        "phone:up*:read-only"
        "phone:test:read-write"
      ];
      enable-login = true;
      enable-signup = false;
      enable-reservations = false;
      # The phone app and Synapse use the API only; serve no web app publicly.
      web-root = "disable";
      cache-duration = "12h";
      # No attachment storage, Firebase credentials or upstream ntfy.sh forwarding.
      attachment-cache-dir = "";
      upstream-base-url = "";
      # Avoid requiring an active subscriber before accepting a UnifiedPush push.
      visitor-subscriber-rate-limiting = false;
      # Per-visitor limits keyed on the client IP nginx forwards (behind-proxy).
      # Hairpinned LAN clients, including Synapse, may share one visitor address,
      # so the daily cap is generous rather than tight.
      visitor-request-limit-burst = 60;
      visitor-request-limit-replenish = "5s";
      visitor-message-daily-limit = 5000;
      visitor-subscription-limit = 30;
    };
  };

  sops.secrets."ntfy/auth-env" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = "root";
    mode = "0400";
    restartUnits = [ "ntfy-sh.service" ];
    # NTFY_AUTH_USERS='phone:<bcrypt password hash>:user'
    # The plaintext password is entered only into the phone/password manager.
  };
}
