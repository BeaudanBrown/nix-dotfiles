{
  inputs,
  pkgs,
  ...
}:
let
  ai = inputs.nix-ai-tools.packages.${pkgs.stdenv.hostPlatform.system};
  # The default provider set bundles grok, opencode, cursor-agent etc.; keep
  # only the agents actually used on work machines.
  t3code = ai.t3code.override {
    providerPackages = [
      ai.claude-code
      ai.codex
    ];
  };
in
{
  environment.systemPackages = [
    (ai.t3code-desktop.override { inherit t3code; })
  ];
}
