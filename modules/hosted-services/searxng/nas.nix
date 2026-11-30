{
  config,
  lib,
  ...
}:
let
  domain = "search.bepis.lol";
  portKey = "searxng";
  port = config.custom.ports.assigned.${portKey};
in
{
  custom.ports.requests = [ { key = portKey; } ];

  hostedServices = [
    {
      inherit domain;
      # Tailnet only: used by agents (pi-web-access) and the operator, not public.
      tailnet = true;
      upstreamHost = "127.0.0.1";
      upstreamPort = toString port;
    }
  ];

  services.searx = {
    enable = true;
    # SEARX_SECRET_KEY=<random>, substituted into settings.server.secret_key.
    environmentFile = config.sops.secrets."searxng/env".path;
    settings = {
      use_default_settings = true;
      general.instance_name = "bepis search";
      server = {
        bind_address = "127.0.0.1";
        inherit port;
        secret_key = "$SEARX_SECRET_KEY";
        # Private tailnet instance behind nginx: no bot limiter (needs Redis).
        limiter = false;
        public_instance = false;
        image_proxy = false;
      };
      # NAS egress is blocked by these engines (CAPTCHA / too many requests), so
      # they only add errors. mwmbl and github return usable results. Revisit
      # with a proxy or search API later.
      engines = [
        {
          name = "duckduckgo";
          disabled = true;
        }
        {
          name = "startpage";
          disabled = true;
        }
        {
          name = "brave";
          disabled = true;
        }
        {
          name = "google";
          disabled = true;
        }
        {
          name = "mwmbl";
          disabled = false;
        }
        {
          name = "github";
          disabled = false;
        }
      ];
      search = {
        # pi-web-access calls /search?format=json; JSON is off by default.
        formats = [
          "html"
          "json"
        ];
      };
    };
  };

  sops.secrets."searxng/env" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = "root";
    mode = "0400";
    restartUnits = [ "searx.service" ];
  };
}
