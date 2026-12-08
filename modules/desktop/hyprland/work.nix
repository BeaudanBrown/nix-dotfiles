{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [ ./autologin-hyprlock.nix ];

  environment.systemPackages = with pkgs; [
    libnotify
    (import ./scripts/hyprland_show_app.nix { inherit pkgs; })
  ];
  users.users.${config.hostSpec.username}.extraGroups = [ "video" ];

  programs.hyprland = {
    enable = true;
    withUWSM = true;
  };
  services = {
    xserver = {
      enable = true;
      autoRepeatDelay = 175;
      autoRepeatInterval = 50;
      xkb = {
        layout = "au";
        variant = "";
        options = "caps:escape";
      };
    };
  };

  # TODO: This is a previous nixos method, investigate
  # gtk.gtk4.theme = config.gtk.theme;

  hm.primary = {
    # tmux-shared keeps the environment of the session that started it. After a
    # Hyprland restart or re-login, point each prompt at the live instance.
    # The common case is one socket test; the glob only runs when it is stale.
    programs.zsh.initContent = ''
      _hyprland_refresh_instance() {
        local run=''${XDG_RUNTIME_DIR:-/run/user/$UID}/hypr
        [[ -n $HYPRLAND_INSTANCE_SIGNATURE && -S $run/$HYPRLAND_INSTANCE_SIGNATURE/.socket.sock ]] && return
        local -a sockets=($run/*/.socket.sock(Nom))
        if (( $#sockets )); then
          export HYPRLAND_INSTANCE_SIGNATURE=''${''${sockets[1]:h}:t}
        else
          unset HYPRLAND_INSTANCE_SIGNATURE
        fi
      }
      autoload -Uz add-zsh-hook
      add-zsh-hook precmd _hyprland_refresh_instance
    '';

    xdg.portal = {
      enable = true;
      config = {
        common.default = [ "hyprland" ];
        hyprland.default = [
          "gtk"
          "hyprland"
        ];
      };
      extraPortals = [
        pkgs.xdg-desktop-portal-gtk
        pkgs.xdg-desktop-portal-hyprland
      ];
    };

    wayland.windowManager.hyprland =
      let
        # Hyprland 0.57 only reads hyprland.lua. Home Manager renders every
        # `settings` attribute as an `hl.<name>(...)` call: options live under
        # `config`, and calls taking several arguments use `_args`.
        env = name: value: {
          _args = [
            name
            value
          ];
        };
        curve = name: x0: y0: x1: y1: {
          _args = [
            name
            {
              type = "bezier";
              points = [
                [
                  x0
                  y0
                ]
                [
                  x1
                  y1
                ]
              ];
            }
          ];
        };
        animation =
          leaf: speed: bezier: style:
          {
            inherit leaf speed bezier;
            enabled = true;
          }
          // lib.optionalAttrs (style != null) { inherit style; };
      in
      {
        enable = true;
        xwayland.enable = true;
        # UWSM owns the graphical-session systemd targets; Home Manager's
        # Hyprland systemd integration conflicts with that startup model.
        systemd.enable = false;
        configType = "lua";

        settings = {
          env = [
            (env "NIXOS_OZONE_WL" "1") # for ozone-based and electron apps to run on wayland
            (env "MOZ_ENABLE_WAYLAND" "1") # for firefox to run on wayland
            (env "MOZ_WEBRENDER" "1") # for firefox to run on wayland
            (env "XDG_SESSION_TYPE" "wayland")
            (env "WLR_NO_HARDWARE_CURSORS" "1")
            (env "WLR_RENDERER_ALLOW_SOFTWARE" "1")
          ];

          config = {
            general = {
              no_focus_fallback = true;
              gaps_out = 5;
              layout = "master";
            };

            master.mfact = 0.5;

            cursor.inactive_timeout = 2;

            input = {
              accel_profile = "flat";
              sensitivity = -0.2;
              repeat_delay = 175;
              repeat_rate = 50;
              kb_options = "caps:escape,fn:escape";
              natural_scroll = false;
              follow_mouse = 2;
              float_switch_override_focus = 0;
              touchpad = {
                natural_scroll = true;
                scroll_factor = 0.3;
                tap_and_drag = true;
              };
            };

            misc = {
              disable_hyprland_logo = true;
              disable_splash_rendering = true;
              mouse_move_focuses_monitor = false;
              enable_anr_dialog = false;
            };

            animations.enabled = true;

            binds = {
              allow_workspace_cycles = true;
              workspace_back_and_forth = true;
            };

            decoration = {
              inactive_opacity = 0.90;
              fullscreen_opacity = 1.0;
              rounding = 7;
            };
          };

          gesture = [
            {
              fingers = 3;
              direction = "horizontal";
              action = "workspace";
            }
          ];

          curve = [
            (curve "easein" 0.1 0 0.5 0)
            (curve "easeinback" 0.35 0 0.95 (-0.3))

            (curve "easeinquint" 0.755 0.05 0.855 0.06)
            (curve "easeoutquint" 0.23 1 0.32 1)

            (curve "easeout" 0.5 1 0.9 1)
            (curve "easeoutback" 0.35 1.35 0.65 1)

            (curve "easeinout" 0.45 0 0.55 1)
          ];

          animation = [
            (animation "fadeIn" 2.5 "easeout" null)
            (animation "windowsIn" 2.5 "easeoutback" "slide")

            (animation "fadeOut" 2.5 "easein" null)
            (animation "windowsOut" 2.5 "easeinquint" "slide")

            (animation "windowsMove" 5 "easeoutquint" null)
            (animation "workspaces" 2.6 "easeoutquint" "slidefade")
          ];
        };
      };
  };
}
