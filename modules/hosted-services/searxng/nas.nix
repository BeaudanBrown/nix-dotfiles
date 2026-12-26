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
    package = pkgs.searxng;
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
      # Engines that are blocked, rate limited or broken from NAS's (residential)
      # IP, so they only add errors. google cse, mwmbl and github return usable
      # results. Retest after upgrading SearXNG.
      engines =
        map
          (name: {
            inherit name;
            disabled = true;
          })
          [
            "duckduckgo"
            "duckduckgo weather"
            "wikidata"
            "startpage"
            "brave"
            "google"
            "google news"
            "google videos"
            "google scholar"
            "reuters"
            "openairedatasets"
            "solidtorrents"
            "tootfinder"
            "dictzone"
            "lingva"
            "openstreetmap"
            "wttr.in"
          ]
        ++
          map
            (name: {
              inherit name;
              disabled = false;
            })
            [
              "mwmbl"
              "github"
              "openmeteo" # weather card: !om <place>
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
