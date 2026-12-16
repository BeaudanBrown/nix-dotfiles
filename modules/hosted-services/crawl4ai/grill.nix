{ lib, ... }:
{
  # The agent presents this token to crawl.bepis.lol (modules/hosted-services/
  # crawl4ai/nas.nix). Same value as NAS's secret of the same name; the T3
  # service reads it through a systemd credential, never from the Nix store.
  sops.secrets."crawl4ai/api-token" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    mode = "0400";
  };
}
