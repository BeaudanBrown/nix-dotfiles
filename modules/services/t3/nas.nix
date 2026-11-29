{ config, lib, ... }:
let
  domain = "t3.bepis.lol";
  grill = config.hostSpecs.grill;
in
{
  # NAS is ingress only; T3 itself runs on grill. Tailnet-only, no new secret.
  hostedServices = [
    {
      inherit domain;
      upstreamHost = grill.tailIP;
      upstreamPort = toString config.services.t3Trial.port;
      tailnet = true;
      webSockets = true;
    }
  ];

  services.nginx.virtualHosts.${domain} = {
    # Pairing links carry bearer tokens: keep URLs out of request/error logs.
    extraConfig = ''
      access_log off;
      error_log /dev/null;
    '';
    # Recommended proxy headers stay on: T3 derives https URLs from
    # X-Forwarded-Proto and requires Origin to match Host. Cookies are untouched.
    # Replaces the shared 600s timeouts (nginx rejects duplicate directives).
    locations."/".extraConfig = lib.mkForce ''
      proxy_request_buffering off;
      proxy_read_timeout 3600s;
      proxy_send_timeout 3600s;
      proxy_buffering off;
    '';
  };
}
