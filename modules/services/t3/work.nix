{
  inputs,
  pkgs,
  ...
}:
let
  ai = inputs.nix-ai-tools.packages.${pkgs.stdenv.hostPlatform.system};
  # The default provider set bundles grok, opencode, cursor-agent etc.; keep
  # only Pi, plus the Claude Code CLI that Pi's subscription extension uses.
  t3code = ai.t3code.override {
    providerPackages = [
      ai.pi
      ai.claude-code
    ];
  };
in
{
  environment.systemPackages = [
    (ai.t3code-desktop.override { inherit t3code; })
  ];
}
