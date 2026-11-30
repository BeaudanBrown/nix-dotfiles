{
  config,
  lib,
  pkgs,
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
    # Stable's 2026-05 build predates engine fixes for DDG's newer bot blocker.
    package = pkgs.unstable.searxng;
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
      # These engines return CAPTCHAs, rate limits or access denied from NAS's
      # (residential) IP, even on the newer package, so they only add errors.
      # google cse, mwmbl and github return usable results. Revisit DDG with the
      # docs' browser-over-SOCKS unblock or a per-engine proxy.
      engines = [
        {
          name = "duckduckgo";
          disabled = true;
        }
        {
          name = "wikidata";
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
