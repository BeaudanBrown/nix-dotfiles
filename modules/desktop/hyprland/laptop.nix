{ ... }:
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
    device = [
      {
        name = "2-synaptics-touchpad";
        sensitivity = 0.8;
      }
      {
        name = "syna3091:00-06cb:82f5-touchpad";
        sensitivity = 0.8;
      }
    ];
  };
}
