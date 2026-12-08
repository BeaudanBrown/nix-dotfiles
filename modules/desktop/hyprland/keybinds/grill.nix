{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Grill has a headless STREAM output for Moonlight. Local keybinds must not
  # focus it or move windows/workspaces onto it; only Sunshine and Moonlight use it.
  localMonitor = lib.getExe (
    import ../scripts/local-monitor.nix {
      inherit pkgs;
      hyprland = config.programs.hyprland.package;
    }
  );
  dynamicStreaming = !config.custom.sunshine.fixedStream;
  # The dynamic session controller owns navigation while it is enabled.
  streamNav = action: ''hl.dsp.exec_cmd("stream-session nav ${action}")'';
in
{
  hypr.launchers = [
    {
      key = "o";
      app = "ghostty --gtk-single-instance=false --title=t480 -e ssh t480";
      workspace = "t480";
      title = "t480";
    }
  ];

  hypr.navigation =
    if dynamicStreaming then
      {
        focusMonitor = streamNav "monitor";
        moveWindow = streamNav "window";
        moveWorkspace = streamNav "workspace-monitor";
        workspacePrevious = streamNav "previous";
        workspaceCycle = streamNav "cycle";
        windowPrevious = streamNav "window-previous";
      }
    else
      let
        local = action: ''hl.dsp.exec_cmd("${localMonitor} ${action}")'';
      in
      {
        focusMonitor = local "focus";
        moveWindow = local "move-window";
        moveWorkspace = local "move-workspace";
        # STREAM's workspace is pinned to STREAM, so per-monitor history cannot reach it.
        workspacePrevious = ''hl.dsp.focus({ workspace = "previous_per_monitor" })'';
        windowPrevious = local "window-previous";
      };
}
