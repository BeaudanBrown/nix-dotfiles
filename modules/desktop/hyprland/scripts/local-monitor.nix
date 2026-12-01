{
  pkgs,
  hyprland ? pkgs.hyprland,
  ...
}:
pkgs.writeShellApplication {
  name = "local-monitor";
  runtimeInputs = [
    hyprland
    pkgs.jq
  ];
  text = builtins.readFile ./local-monitor.sh;
}
