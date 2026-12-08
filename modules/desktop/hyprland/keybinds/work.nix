{
  config,
  lib,
  pkgs,
  ...
}:
let
  isGrill = config.hostSpec.hostName == "grill";
  dynamicStreaming = isGrill && !config.custom.sunshine.fixedStream;
  nav = config.hypr.navigation;

  # Lua dispatcher expressions, so every bind below reads as `keys -> action`.
  lua = lib.generators.toLua { };
  dsp = {
    exec = cmd: "hl.dsp.exec_cmd(${lua cmd})";
    focusWorkspace = name: "hl.dsp.focus({ workspace = ${lua name} })";
    moveToWorkspace = name: "hl.dsp.window.move({ workspace = ${lua name} })";
    moveToWorkspaceSilent = name: "hl.dsp.window.move({ workspace = ${lua name}, follow = false })";
    resize = x: y: "hl.dsp.window.resize({ x = ${toString x}, y = ${toString y}, relative = true })";
  };

  # Build the hyprland_show_app command and 3 binds for each launcher
  launchProgram =
    {
      key,
      app,
      workspace,
      class ? null,
      title ? null,
    }:
    let
      appCmd =
        "hyprland_show_app -a \"${app}\""
        + (if class != null then " -c ${class}" else "")
        + (if workspace != null then " -w ${workspace}" else "")
        + (if title != null then " -t \"${title}\"" else "");
    in
    [
      {
        keys = "SUPER + ${key}";
        action =
          if dynamicStreaming && app == "steam" then dsp.exec "stream-session nav steam" else dsp.exec appCmd;
      }
      {
        keys = "SUPER + ALT + ${key}";
        action =
          if dynamicStreaming && app == "steam" then
            dsp.exec "stream-session nav steam-pull"
          else
            dsp.exec "${appCmd} -p";
      }
      {
        keys = "SUPER + SHIFT + ${key}";
        action = dsp.moveToWorkspace "name:${workspace}";
      }
    ];

  # Hyprland 0.57 rejects `name:<digits>`, so the number row targets the plain
  # numbered workspaces. Workspace 0 does not exist, so the 0 key selects 10.
  workspaces = map (n: {
    key = toString n;
    id = toString (if n == 0 then 10 else n);
  }) (lib.range 0 9);

  rofiBrowse = pkgs.writeShellApplication {
    name = "rofi-browse";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.fd
      pkgs.nautilus
      pkgs.procps
      pkgs.rofi
      pkgs.uwsm
    ];
    text = ''
      pidfile="''${XDG_RUNTIME_DIR:-/tmp}/rofi-browse.pid"

      # Treat Super+P as a toggle without sharing rofi's global pidfile. A
      # lingering directory chooser must not prevent the application launcher
      # or password prompts from opening.
      if [[ -s "$pidfile" ]]; then
        existing_pid="$(cat "$pidfile")"
        if [[ "$existing_pid" =~ ^[0-9]+$ ]] \
          && kill -0 "$existing_pid" 2>/dev/null \
          && [[ "$(ps -p "$existing_pid" -o comm=)" == "rofi" ]]; then
          kill "$existing_pid"
          rm -f "$pidfile"
          exit 0
        fi
        rm -f "$pidfile"
      fi
      trap 'rm -f "$pidfile"' EXIT

      cd "$HOME"
      if ! selection="$(${pkgs.fd}/bin/fd \
        --type directory \
        --max-depth 5 \
        --strip-cwd-prefix \
        --exclude .cache \
        --exclude .direnv \
        --exclude .git \
        --exclude .venv \
        --exclude nas \
        --exclude node_modules \
        --exclude result \
        --exclude target \
        --exclude venv \
        | rofi \
          -dmenu \
          -i \
          -matching fuzzy \
          -no-custom \
          -p Browse \
          -pid "$pidfile")"; then
        exit 0
      fi

      if [[ -n "$selection" ]]; then
        uwsm app -S both -- nautilus "$HOME/$selection"
      fi
    '';
  };

  screenshot_monitor_region = pkgs.writeShellApplication {
    name = "screenshot_monitor_region";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.grim
      pkgs.hyprland
      pkgs.imagemagick
      pkgs.imv
      pkgs.jq
      pkgs.slurp
      pkgs.wl-clipboard
    ];
    text = ''
      set -euo pipefail

      tmpdir="$(mktemp -d)"
      shot="$tmpdir/screenshot.png"
      viewer_pid=""

      cleanup() {
        if [ -n "$viewer_pid" ]; then
          kill "$viewer_pid" 2>/dev/null || true
        fi
        rm -rf "$tmpdir"
      }
      trap cleanup EXIT

      cursor="$(hyprctl cursorpos | tr -d ' ')"
      mouse_x="''${cursor%,*}"
      mouse_y="''${cursor#*,}"

      monitors="$(hyprctl -j monitors)"
      monitor="$(${pkgs.jq}/bin/jq -c --argjson x "$mouse_x" --argjson y "$mouse_y" '
        first(
          .[]
          | select(
              $x >= .x and $x < (.x + .width) and
              $y >= .y and $y < (.y + .height)
            )
        ) // first(.[] | select(.focused == true))
      ' <<< "$monitors")"

      output="$(${pkgs.jq}/bin/jq -r '.name' <<< "$monitor")"
      monitor_x="$(${pkgs.jq}/bin/jq -r '.x' <<< "$monitor")"
      monitor_y="$(${pkgs.jq}/bin/jq -r '.y' <<< "$monitor")"
      monitor_w="$(${pkgs.jq}/bin/jq -r '.width' <<< "$monitor")"
      monitor_h="$(${pkgs.jq}/bin/jq -r '.height' <<< "$monitor")"

      # Capture immediately, including the cursor, so hover-only UI state is frozen.
      grim -c -o "$output" "$shot"

      # Fullscreen windows generally open on the focused Hyprland monitor.
      hyprctl dispatch "hl.dsp.focus({ monitor = \"$output\" })" >/dev/null || true
      imv -i posthoc-screenshot -f -s full -b 000000 "$shot" &
      viewer_pid="$!"

      # Give the fullscreen image viewer a moment to map before selecting over it.
      sleep 0.15

      selection="$(slurp)" || exit 0
      pos="''${selection%% *}"
      size="''${selection#* }"
      sel_x="''${pos%,*}"
      sel_y="''${pos#*,}"
      sel_w="''${size%x*}"
      sel_h="''${size#*x}"

      sel_right=$((sel_x + sel_w))
      sel_bottom=$((sel_y + sel_h))
      mon_right=$((monitor_x + monitor_w))
      mon_bottom=$((monitor_y + monitor_h))

      crop_left="$sel_x"
      crop_top="$sel_y"
      crop_right="$sel_right"
      crop_bottom="$sel_bottom"

      if [ "$crop_left" -lt "$monitor_x" ]; then crop_left="$monitor_x"; fi
      if [ "$crop_top" -lt "$monitor_y" ]; then crop_top="$monitor_y"; fi
      if [ "$crop_right" -gt "$mon_right" ]; then crop_right="$mon_right"; fi
      if [ "$crop_bottom" -gt "$mon_bottom" ]; then crop_bottom="$mon_bottom"; fi

      crop_w=$((crop_right - crop_left))
      crop_h=$((crop_bottom - crop_top))
      if [ "$crop_w" -le 0 ] || [ "$crop_h" -le 0 ]; then
        exit 0
      fi

      crop_x=$((crop_left - monitor_x))
      crop_y=$((crop_top - monitor_y))

      magick "$shot" -crop "''${crop_w}x''${crop_h}+''${crop_x}+''${crop_y}" +repage png:- \
        | wl-copy --type image/png
    '';
  };

  # `keys` uses hl.bind syntax ("SUPER + SHIFT + x"); `action` is a Lua
  # dispatcher expression; `flags` is passed through as the bind options.
  baseBinds = [
    # Program launchers (rofi etc.)
    {
      keys = "SUPER + space";
      action = dsp.exec "rofi -show drun -matching fuzzy";
    }
    {
      keys = "SUPER + p";
      action = dsp.exec "${rofiBrowse}/bin/rofi-browse";
    }
    {
      keys = "SUPER + i";
      action = dsp.exec "${pkgs.rofi-rbw-wayland}/bin/rofi-rbw";
    }

    # Screenshot region to clipboard
    {
      keys = "Print";
      action = dsp.exec "${pkgs.grim}/bin/grim -g \"$(${pkgs.slurp}/bin/slurp)\" - | wl-copy";
    }

    # Screenshot the monitor under the mouse, then crop that frozen image to clipboard.
    {
      keys = "SHIFT + Print";
      action = dsp.exec "${screenshot_monitor_region}/bin/screenshot_monitor_region";
    }

    # Legacy NAS-backed push-to-dictate fallback:
    # SUPER + z -> stt-dictate toggle

    # Local Moonshine streaming push-to-dictate
    {
      keys = "SUPER + z";
      action = dsp.exec "stt-dictate-local toggle";
    }

    # Push-to-assistant (STT → LLM → TTS + paste)
    {
      keys = "SUPER + SHIFT + z";
      action = dsp.exec "stt-assist toggle";
    }

    # Push-to-thought-capture (STT → structured thought store on grill)
    {
      keys = "SUPER + ALT + z";
      action = dsp.exec "thought-capture toggle";
    }

    # Basic binds
    {
      keys = "SUPER + x";
      action = dsp.exec "hyprlock";
    }
    {
      keys = "SUPER + SHIFT + x";
      action = dsp.exec "systemctl hibernate";
    }
    {
      keys = "SUPER + q";
      action = "hl.dsp.window.close()";
    }
    {
      keys = "SUPER + SHIFT + e";
      action = "hl.dsp.exit()";
    }
    {
      keys = "SUPER + f";
      action = ''hl.dsp.window.fullscreen({ mode = "maximized" })'';
    }
    {
      keys = "SUPER + SHIFT + f";
      action = ''hl.dsp.window.fullscreen({ mode = "fullscreen" })'';
    }
    {
      keys = "SUPER + SHIFT + space";
      action = ''hl.dsp.window.float({ action = "toggle" })'';
    }

    # Special workspace
    {
      keys = "SUPER + u";
      action = ''hl.dsp.workspace.toggle_special("special")'';
    }
    {
      keys = "SUPER + SHIFT + u";
      action = dsp.moveToWorkspaceSilent "special";
    }

    {
      keys = "SUPER + TAB";
      action = nav.workspacePrevious;
    }
    {
      keys = "SUPER + SHIFT + TAB";
      action = nav.workspaceCycle;
    }
    {
      keys = "ALT + TAB";
      action = nav.windowPrevious;
    }

    # Media
    {
      keys = "SUPER + SHIFT + equal";
      action = dsp.exec "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
    }
    {
      keys = "SUPER + SHIFT + p";
      action = dsp.exec "playerctl play-pause";
    }
    {
      keys = "SUPER + period";
      action = dsp.exec "playerctl next";
    }
    {
      keys = "SUPER + comma";
      action = dsp.exec "playerctl previous";
    }

    # Monitor switching
    {
      keys = "SUPER + h";
      action = nav.focusMonitor;
    }
    {
      keys = "SUPER + SHIFT + h";
      action = nav.moveWindow;
    }
    {
      keys = "SUPER + ALT + h";
      action = nav.moveWorkspace;
    }

    # Window focus
    {
      keys = "SUPER + j";
      action = ''hl.dsp.layout("cyclenext")'';
    }
    {
      keys = "SUPER + k";
      action = ''hl.dsp.layout("cycleprev")'';
    }
    {
      keys = "SUPER + l";
      action = ''hl.dsp.layout("focusmaster")'';
    }

    # Window movement
    {
      keys = "SUPER + SHIFT + j";
      action = ''hl.dsp.layout("swapnext")'';
    }
    {
      keys = "SUPER + SHIFT + k";
      action = ''hl.dsp.layout("swapprev")'';
    }
    {
      keys = "SUPER + SHIFT + l";
      action = ''hl.dsp.layout("swapwithmaster")'';
    }
  ]
  ++ map (w: {
    keys = "SUPER + ${w.key}";
    action = dsp.focusWorkspace w.id;
  }) workspaces
  ++ map (w: {
    keys = "SUPER + SHIFT + ${w.key}";
    action = dsp.moveToWorkspaceSilent w.id;
  }) workspaces;

  # Held keys that repeat while down.
  repeatBinds = [
    {
      keys = "SUPER + equal";
      action = dsp.exec "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+";
    }
    {
      keys = "SUPER + minus";
      action = dsp.exec "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-";
    }

    {
      keys = "SUPER + b";
      action = dsp.exec "${pkgs.brightnessctl}/bin/brightnessctl set +10%";
    }
    {
      keys = "SUPER + SHIFT + b";
      action = dsp.exec "${pkgs.brightnessctl}/bin/brightnessctl set 10%-";
    }

    {
      keys = "SUPER + CTRL + h";
      action = dsp.resize (-20) 0;
    }
    {
      keys = "SUPER + CTRL + l";
      action = dsp.resize 20 0;
    }
    {
      keys = "SUPER + CTRL + k";
      action = dsp.resize 0 (-20);
    }
    {
      keys = "SUPER + CTRL + j";
      action = dsp.resize 0 20;
    }
  ];

  toBind =
    flags:
    { keys, action }:
    {
      _args = [
        keys
        (lib.generators.mkLuaInline action)
      ]
      ++ lib.optional (flags != { }) flags;
    };
in
{
  hypr.launchers = [
    {
      key = "Return";
      app = "ghostty --title=main-terminal";
      workspace = "ghostty";
      title = "main-terminal";
    }
    {
      key = "s";
      app = "slack";
      workspace = "Slack";
      class = "slack";
    }
    {
      key = "c";
      app = "signal-desktop";
      workspace = "Signal";
      class = "signal";
    }
    {
      key = "w";
      app = "brave";
      workspace = "Brave";
      class = "brave-browser";
    }
    {
      key = "m";
      app = "spotify";
      workspace = "Spotify";
      class = "Spotify";
    }
    {
      key = "n";
      app = "element-desktop";
      workspace = "Element";
      class = "element-desktop";
    }
    config.hypr.windowsLauncher
    {
      key = "g";
      app = "steam";
      workspace = "Steam";
      class = "steam";
    }
    {
      key = "d";
      app = "discord";
      workspace = "Discord";
      class = "discord";
    }
    {
      key = "y";
      app = "ghostty --gtk-single-instance=false --title=nas -e ssh nas";
      workspace = "nas";
      title = "nas";
    }
    {
      key = "a";
      app = "ghostty --gtk-single-instance=false --title=agent -e ssh agent";
      workspace = "agent";
      title = "agent";
    }
    {
      key = "r";
      app = "ghostty --gtk-single-instance=false --title=rozzy -e ssh rozzy";
      workspace = "rozzy";
      title = "rozzy";
    }
    {
      # Super+T toggles T3 Code (desktop app from modules/services/t3/work.nix).
      key = "t";
      app = "t3code-desktop";
      workspace = "T3";
      class = "com.t3tools.T3Code";
    }
    {
      key = "semicolon";
      app = "ghostty --gtk-single-instance=false --title=bottom -e ssh bottom";
      workspace = "bottom";
      title = "bottom";
    }
  ];

  hm.primary.wayland.windowManager.hyprland.settings = {
    bind = [
      # Move/resize windows with the mouse.
      {
        _args = [
          "SUPER + mouse:272"
          (lib.generators.mkLuaInline "hl.dsp.window.drag()")
          { mouse = true; }
        ];
      }
      {
        _args = [
          "SUPER + mouse:273"
          (lib.generators.mkLuaInline "hl.dsp.window.resize()")
          { mouse = true; }
        ];
      }
    ]
    ++ map (toBind { }) (baseBinds ++ lib.concatMap launchProgram config.hypr.launchers)
    ++ map (toBind { repeating = true; }) repeatBinds;
  };
}
