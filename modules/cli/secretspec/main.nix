{
  inputs,
  pkgs,
  ...
}:
let
  tools = inputs.agent-tools-nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system};
in
{
  environment.systemPackages = [
    tools.secretspec
    pkgs.bitwarden-cli
  ];
  # No vault contents or unlock sessions are generated, copied or synchronized.
  # `bw config server` and login/unlock remain explicit normal-user operations.
  hm.primary.home.sessionVariables.SECRETSPEC_PROVIDER = "bw://?server=https://pw.bepis.lol";
}
