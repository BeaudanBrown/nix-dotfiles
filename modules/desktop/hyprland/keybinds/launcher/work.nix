{ lib, ... }:
let
  launcherType =
    with lib.types;
    submodule (
      { ... }:
      {
        options = {
          key = lib.mkOption { type = str; };
          app = lib.mkOption { type = str; };
          workspace = lib.mkOption { type = str; };
          class = lib.mkOption {
            type = nullOr str;
            default = null;
          };
          title = lib.mkOption {
            type = nullOr str;
            default = null;
          };
        };
      }
    );
in
{
  options.hypr = {
    launchers = lib.mkOption {
      type = with lib.types; listOf launcherType;
      default = [ ];
      description = "Launcher entries that get converted to Hyprland binds.";
    };

    windowsLauncher = lib.mkOption {
      type = launcherType;
      default = {
        key = "v";
        app = "launch_windows";
        workspace = "Windows";
        class = "VirtualBox Machine";
      };
      description = "Launcher entry for the Windows VM shortcut.";
    };

    # Hyprland bind actions (dispatcher plus arguments) for monitor and
    # previous-window/workspace navigation. Hosts with a headless streaming
    # output override these so the output cannot be focused or moved to.
    navigation = lib.mapAttrs (_: default: lib.mkOption { type = lib.types.str; inherit default; }) {
      focusMonitor = "focusmonitor, +1";
      moveWindow = "movewindow, mon:+1";
      moveWorkspace = "moveworkspacetomonitor, e+0 +1";
      workspacePrevious = "workspace,previous";
      workspaceCycle = "workspace,m+1";
      windowPrevious = "focusCurrentOrLast";
    };
  };
}
