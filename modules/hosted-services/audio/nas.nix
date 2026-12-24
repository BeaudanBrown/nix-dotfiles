{
  config,
  lib,
  ...
}:
let
  domain = "audio.bepis.lol";
  grill = config.hostSpecs.grill;
  llm = config.custom.localLlm;
  authHeader = config.sops.templates."audio-nginx-auth.conf";
in
{
  # NAS is ingress only; audio.cpp runs on grill behind llama-swap.
  # Tailnet only, and the tailnet is the only access control.
  hostedServices = [
    {
      inherit domain;
      tailnet = true;
      upstreamHost = grill.tailIP;
      upstreamPort = toString llm.port;
    }
  ];

  services.nginx.virtualHosts.${domain}.locations."/" = {
    # Everything maps under /audiocpp/, so the key added below cannot reach
    # llama-swap's LLM or admin endpoints.
    proxyPass = lib.mkForce "http://${grill.tailIP}:${toString llm.port}/audiocpp/";
    # Replaces the shared 600s timeouts: a generation is one long request.
    extraConfig = lib.mkForce ''
      include ${authHeader.path};
      proxy_request_buffering off;
      proxy_buffering off;
      proxy_read_timeout 3600s;
      proxy_send_timeout 3600s;
    '';
  };

  sops.templates."audio-nginx-auth.conf" = {
    owner = config.services.nginx.user;
    mode = "0400";
    reloadUnits = [ "nginx.service" ];
    content = ''
      proxy_set_header Authorization "Bearer ${config.sops.placeholder."pi/local_llm_api"}";
    '';
  };
}
