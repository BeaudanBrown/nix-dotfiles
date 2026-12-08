{ config, lib, ... }:
{
  hm.primary.services.hypridle = {
    enable = true;
    settings = {
      general = {
        lock_cmd = "pidof hyprlock || hyprlock";
        before_sleep_cmd = "hyprlock";
        after_sleep_cmd = "hyprctl dispatch 'hl.dsp.dpms({ action = \"enable\" })'";
      };
      listener = [
        {
          timeout = 900;
          on-timeout = "hyprlock";
        }
      ]
      ++ lib.optionals (config.hostSpec.hostName != "grill") [
        {
          timeout = 1800;
          on-timeout = "systemctl suspend";
        }
        # TODO: Add laptop brightness lower
      ];
    };
  };
}
