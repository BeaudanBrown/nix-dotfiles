{ config, lib, ... }:
{
  hm.primary.wayland.windowManager.hyprland.settings.monitor = [
    {
      output = "DP-1";
      mode = "2560x1440@144";
      position = "0x0";
      scale = 1;
      vrr = 1;
    }
    {
      output = "DP-2";
      mode = "2560x1440@144";
      position = "2560x0";
      scale = 1;
      vrr = 1;
    }
  ]
  ++ lib.optional config.custom.sunshine.fixedStream {
    output = "STREAM";
    mode = "1920x1080@60";
    position = "10000x10000";
    scale = 1;
  };
}
