{ config, lib, ... }:
let
  # Hyprland 0.57 window rules are tables: `match` holds the selectors and every
  # other attribute is an effect.
  matchClass = class: { match.class = class; };
  matchTitle = title: { match.title = title; };
  rule = effect: match: effect // match;
  rules = effect: matches: builtins.map (rule effect) matches;

  # The old "5% 10%" sizes become expressions against the monitor size.
  monitorFraction = x: y: [
    "monitor_w*${toString x}"
    "monitor_h*${toString y}"
  ];

  defaultRules = [
    (rule { float = true; } (matchClass "(.*)"))
  ];
  # misc.new_float_force_onscreen (default 2) keeps the window fully visible,
  # which is what the old `onscreen cursor` argument did.
  onCursorWindows = rules {
    move = [
      "cursor_x"
      "cursor_y"
    ];
  } [ zoomMenu ];
  rightClickWindows = rules { size = monitorFraction 0.05 0.1; } [ zoomMenu ];
  zoomMenu = {
    match = {
      class = "(zoom)";
      title = "(menu window)";
    };
  };
  tilingWindows = rules { tile = true; } [
    (matchClass "(com.mitchellh.ghostty)")
    (matchClass "(agent)")
    (matchClass "(nas)")
    (matchClass "(rozzy)")
    (matchClass "(t480)")
    (matchClass "(grill)")
    (matchClass "(bottom)")
    (matchClass "(com.t3tools.T3Code)")
    (matchClass "(signal)")
    (matchClass "(element-desktop)")
    (matchClass "(brave-browser)")
    (matchClass "(slack)")
    (matchClass "(steam)")
    (matchTitle "(Caprine)")
    (matchClass "(discord)")
    (matchTitle "^(Spotify.*)")
    (matchTitle "^(Immich.*)")
    (matchClass "(teams-for-linux)")
    (matchClass "^(libreoffice.*)$")
    (matchClass "(VirtualBox Manager)")
    (matchClass "(org.qbittorrent.qBittorrent)")
    (matchClass "(net.lutris.Lutris)")
    (matchClass "(@joplin/app-desktop)")
    (matchClass "(Github Desktop)")
    (matchClass "(com.obsproject.Studio)")
    (matchClass "(vlc)")
    (matchClass "(org.freecad.FreeCAD)")
  ];
  fullscreenWindows = rules { fullscreen = true; } [
    # Steam game windows, without fullscreening the Steam client itself.
    (matchClass "^(steam_app_[0-9]+)$")
    (matchClass "(VirtualBox Machine)")
    {
      match = {
        class = "(remote-viewer)";
        title = "^(windows)$";
      };
    }
  ];
  nonFullscreenWindows = rules { suppress_event = "fullscreen maximize"; } [
    (matchClass "^(libreoffice.*)$")
  ];
  tallWindows = rules { size = monitorFraction 0.3 0.6; } [
    (matchClass "(nm-openconnect-auth-dialog)")
  ];
  largeWindows = rules { size = monitorFraction 0.6 0.6; } [
    (matchClass "(org.gnome.Nautilus)")
    (matchClass "(org.pulseaudio.pavucontrol)")
    (matchTitle "^(Connect to VPN .*)")
    (matchClass "(zoom)")
  ];
  instantWindows = rules { no_anim = true; } [
    (matchClass "(Rofi)")
  ];
  extraRules = [
    (rule { size = monitorFraction 0.4 0.8; } (matchClass "(org.pwmt.zathura)"))
  ];
  noAnimationRules = [
    (rule { no_anim = true; } (matchClass "^(ueberzugpp_.*)$"))
    (rule { no_blur = true; } (matchClass "^(ueberzugpp_.*)$"))
    (rule { no_shadow = true; } (matchClass "^(ueberzugpp_.*)$"))
    (rule { border_size = 0; } (matchClass "^(ueberzugpp_.*)$"))
  ];

  unnamedRules =
    defaultRules
    ++ tilingWindows
    ++ fullscreenWindows
    ++ nonFullscreenWindows
    ++ instantWindows
    ++ tallWindows
    ++ largeWindows
    ++ extraRules
    ++ noAnimationRules
    ++ onCursorWindows
    ++ rightClickWindows;
  namedRules = builtins.genList (
    i: { name = "windowrule-${toString i}"; } // builtins.elemAt unnamedRules i
  ) (builtins.length unnamedRules);
in
{
  hm.primary.wayland.windowManager.hyprland = {
    enable = true;
    xwayland.enable = true;

    settings.window_rule =
      namedRules
      ++ lib.optionals (config.hostSpec.hostName == "grill") [
        {
          name = "streaming-fullscreen";
          match = {
            workspace = "name:streaming";
            modal = false;
          };
          fullscreen = true;
        }
      ];
  };
}
