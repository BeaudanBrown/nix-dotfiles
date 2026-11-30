{ config, inputs, ... }:
{
  # Trial: run direnv in a background daemon so the prompt returns immediately.
  # The upstream module disables direnv's own shell hooks; direnv, nix-direnv,
  # the whitelist and project .envrc files are unchanged. Outside a multiplexer
  # it falls back to synchronous direnv.
  hm.primary.imports = [ inputs.direnv-instant.homeModules.direnv-instant ];
  hm.primary.programs.direnv-instant = {
    enable = true;
    # Literal path: the wrapper bakes it in unexpanded. Truncated per daemon start.
    settings.debug_log = "${config.hostSpec.home}/.cache/direnv-instant.log";
  };
}
