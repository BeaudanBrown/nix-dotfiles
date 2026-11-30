{
  pkgs,
  config,
  ...
}:
{
  environment = {
    systemPackages = [ pkgs.brave ];
    variables.BROWSER = "brave";
  };

  programs.chromium.defaultSearchProviderEnabled = true;
  # Private SearXNG on the tailnet (modules/hosted-services/searxng/nas.nix).
  # Only reachable from tailnet devices.
  programs.chromium.defaultSearchProviderSearchURL = "https://search.bepis.lol/search?q={searchTerms}";
  programs.chromium.extraOpts = {
    "DefaultSearchProviderName" = "bepis search";
    "DefaultSearchProviderKeyword" = "s";
    "PasswordManagerEnabled" = false;
    "PasswordManagerPasskeysEnabled" = false;
    "SpellcheckEnabled" = true;
    "SpellcheckLanguage" = [ "en-AU" ];
    "DefaultDownloadDirectory" = "${config.hostSpec.home}/downloads";
    "DefaultNotificationsSetting" = 2;
    "AutofillCreditCardEnabled" = false;
    "AutofillAddressEnabled" = false;
  };

  hm.primary.xdg = {
    mimeApps = {
      enable = true;
      # to see available > ls /run/current-system/sw/share/applications/
      defaultApplications = {
        "x-scheme-handler/http" = [ "brave-browser.desktop" ];
        "x-scheme-handler/https" = [ "brave-browser.desktop" ];
      };
    };
  };
}
