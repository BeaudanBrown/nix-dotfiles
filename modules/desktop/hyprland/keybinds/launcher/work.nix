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

    # Hyprland Lua dispatcher expressions for monitor and previous-window or
    # workspace navigation, passed to hl.bind. Hosts with a headless streaming
    # output override these so the output cannot be focused or moved to.
    navigation =
      lib.mapAttrs
        (
          _: default:
          lib.mkOption {
            type = lib.types.str;
            inherit default;
          }
        )
        {
          focusMonitor = ''hl.dsp.focus({ monitor = "+1" })'';
          moveWindow = ''hl.dsp.window.move({ monitor = "+1" })'';
          moveWorkspace = ''hl.dsp.workspace.move({ monitor = "+1" })'';
          workspacePrevious = ''hl.dsp.focus({ workspace = "previous" })'';
          workspaceCycle = ''hl.dsp.focus({ workspace = "m+1" })'';
          windowPrevious = "hl.dsp.focus({ last = true })";
        };
  };
}
