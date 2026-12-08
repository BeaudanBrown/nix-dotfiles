{ lib, ... }:
{
  hm.primary.wayland.windowManager.hyprland.settings = {
    monitor = [
      {
        output = "eDP-1";
        mode = "1920x1080@60";
        position = "0x0";
        scale = 1;
      }
      {
        output = "";
        mode = "preferred";
        position = "auto-up";
        scale = 1;
      }
    ];
    config.input = {
      sensitivity = lib.mkForce 0.2;
      touchpad.scroll_factor = lib.mkForce 0.6;
    };
    device = [
      {
        name = "synps/2-synaptics-touchpad";
        # The Lua config only accepts -1.0..1.0 (it rejects the old 1.6).
        sensitivity = 1.0;
        accel_profile = "flat";
      }
    ];
  };
}
