{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.services.t3Trial;
  dsh = config.services.dshTrial;
  system = pkgs.stdenv.hostPlatform.system;
  ai = inputs.nix-ai-tools.packages.${system};
  workshop = inputs.agent-workshop.packages.${system};
  agentPage = import ../../cli/agent-page/settings.nix;
  t3 = cfg.package;
  pi = cfg.piPackage;
  claudeCode = ai.claude-code;

  # Same identity and state root as DSH (see specs/t3-agent-trial.md); each
  # service keeps its own subdirectories, runtime directory and log.
  user = "dsh-agent";
  state = "/var/lib/dsh-agent";
  t3Home = "${state}/t3";
  home = "${state}/t3-home";
  piDir = "${state}/pi";
  claudeCodeDir = "${state}/claude-code";
  log = "${state}/t3-service.log";
  unit = "t3-agent";
  runtimeDirectory = "t3-agent";
  credential = "/run/credentials/${unit}.service/local-llm-api-key";
  crawl4aiCredential = "/run/credentials/${unit}.service/crawl4ai-api-token";

  # Ordinary programs agents reached for and did not find. Anything rarer comes
  # from `nix shell`, which piAgentsMd explains.
  commonTools = with pkgs; [
    acl
    bc
    binutils
    curl
    ffmpeg-headless
    file
    gawk
    getent
    gnumake
    gnutar
    gzip
    hostname
    iproute2
    jq
    nodejs
    pandoc
    perl
    python3
    shellcheck
    unzip
    which
    xxd
    zsh
    zstd
  ];
  runtime = pkgs.buildEnv {
    name = "t3-agent-runtime";
    paths =
      dsh.runtimePackages
      ++ [
        pi
        claudeCode
        pkgs.fd
      ]
      ++ commonTools;
  };
  agentFontsConf = pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; };
  etcSource = name: config.environment.etc.${name}.source;

  hasLocalLlm =
    lib.hasAttrByPath [ "custom" "localLlm" ] config
    && lib.hasAttrByPath [ "sops" "secrets" "pi/local_llm_api" ] config;
  localLlmProvider = import ../../cli/pi-harness/local-llm-provider.nix {
    inherit lib;
    localLlm = config.custom.localLlm;
    # systemd copies the operator's existing key into this unit's private
    # credentials directory; the sops file itself stays beau-only.
    apiKey = "!cat ${credential}";
  };

  # Nix-owned Pi files, bind-mounted read-only into the writable agent dir.
  # Pi still writes models-store.json, locks and sessions. Claude Code owns its
  # subscription credentials in claudeCodeDir, outside Pi's auth.json.
  # HPC llama.cpp router (BeaudanBrown/glm5-gguf-nix-flake, `slurm-batch.sh
  # --router`): reachable over the tailnet only while its SLURM job runs, so
  # requests fail fast otherwise. Same key as the Grill server.
  hpcProvider = {
    name = "HPC (M3)";
    inherit (cfg.hpcRouter) baseUrl;
    api = "openai-completions";
    apiKey = "!cat ${credential}";
    compat = {
      supportsDeveloperRole = false;
      supportsStrictMode = false;
      maxTokensField = "max_tokens";
    };
    models = cfg.hpcRouter.models;
  };

  piModels = pkgs.writeText "t3-pi-models.json" (
    builtins.toJSON {
      providers = lib.optionalAttrs hasLocalLlm (
        { local-llm = localLlmProvider; } // lib.optionalAttrs cfg.hpcRouter.enable { hpc = hpcProvider; }
      );
    }
  );
  # Pi extensions loaded from pinned store paths. Add future plugins here.
  piWebAccess = pkgs.callPackage ../../../packages/pi-web-access.nix { };
  piBgBash = pkgs.callPackage ../../../packages/pi-bg-bash.nix { };
  piExtensions = [
    "${inputs.pi-claude-code}/src/index.ts"
    "${piWebAccess}/index.ts"
    "${piBgBash}/src/index.ts"
  ];

  # Self-hosted Crawl4AI on NAS (modules/hosted-services/crawl4ai) renders
  # JavaScript pages for fetch_content. Only wired where grill declares the
  # token secret, so hosts and test fixtures without it are unchanged.
  hasCrawl4ai = lib.hasAttrByPath [ "sops" "secrets" "crawl4ai/api-token" ] config;

  # pi-web-access reads $PI_CODING_AGENT_DIR/web-search.json. Search stays on
  # the tailnet SearXNG only; summaries are opt-in per call and use Haiku.
  piWebSearch = pkgs.writeText "t3-pi-web-search.json" (
    builtins.toJSON (
      {
        searxngBaseUrl = "https://search.bepis.lol";
        webSearch.allowedProviders = [ "searxng" ];
        # search.bepis.lol resolves to a tailnet (CGNAT) address, which the SSRF
        # guard otherwise blocks.
        ssrf.allowRanges = [ "100.64.0.0/10" ];
        # Raw results by default; agents pass workflow = "auto-summary" to opt in.
        workflow = "none";
        summaryModel = "claude-code/claude-haiku-5-5";
        queryRewriteModel = "claude-code/claude-haiku-5-5";
        fetch = {
          answerProvider = "claude-code";
          answerModel = "claude-haiku-5-5";
        };
        # Headless service: no browser cookies or curator UI.
        allowBrowserCookies = false;
        autoOpenBrowser = false;
      }
      // lib.optionalAttrs hasCrawl4ai {
        # Tried after plain HTTP and Readability fail, so ordinary pages never
        # reach it. The token is read from a systemd credential at call time and
        # never enters the Nix store. Third-party hosted fetchers stay off.
        crawl4aiBaseUrl = "https://crawl.bepis.lol";
        crawl4aiApiToken = "!cat ${crawl4aiCredential}";
      }
    )
  );

  piSettings = pkgs.writeText "t3-pi-settings.json" (
    builtins.toJSON {
      # Route Claude turns through the pinned pi-claude-code extension and the
      # official Claude Code CLI; local Qwen stays selectable in T3.
      defaultProvider = "claude-code";
      defaultModel = "default";
      extensions = piExtensions;
      # RPC mode loads no project files without trust; /agent is trusted as a whole.
      defaultProjectTrust = "always";
      # Codemode lets one turn batch and chain tool calls in a script, saving the
      # Claude Code process restart and replay pi-claude-code pays per tool round.
      # Mode "on" keeps the ordinary tools declared next to it.
      defaultTools = [ "+codemode" ];
      codemode.mode = "on";
      lastChangelogVersion = pi.version;
      quietStartup = true;
      enableAnalytics = false;
    }
  );
  piAgentsMd = pkgs.writeText "t3-pi-AGENTS.md" ''
    # Agent environment (T3 trial on grill)

    - You run as the unprivileged `dsh-agent` user in a restricted systemd
      service: no sudo, Docker, personal home directories or host secrets.
    - Projects live in `/agent`, shared with the operator and synced to other
      hosts by Syncthing. Follow `/agent/AGENTS.md` for the layout: each
      repository is checked out at `/agent/<group>/<repo>` and T3 creates and
      removes task worktrees in `/agent/.t3-worktrees`. One writing host per project.
    - Never put secrets or live database storage in `/agent`.
    - `secretspec run -- <command>` resolves mock values only. Real credentials
      are deliberately absent; do not try to obtain them.
    - Enter project toolchains explicitly, e.g. `nix develop -c make test`; there
      is no automatic direnv. Nix builds run through the daemon as an untrusted user.
    - Git over SSH works for github.com and git.bepis.lol only (pinned host keys).
      There is no GitHub API token.
    - NFS/RPC ports are blocked.
    - `/tmp` is wiped whenever the T3 service restarts, including on rebuilds.
      Keep reports, logs and scripts you may need later in `/var/lib/dsh-agent`
      or the project.
    - Long commands: run anything that may take over a minute with bash
      `background: true`, then carry on with independent work or end your turn.
      You are woken with the exit code and last output; never poll with `sleep`.
      `bash_output` shows a job's output so far; `bash_tasks` lists jobs and
      `bash_kill` stops one (both callable from codemode). Do not edit files a
      running check reads. T3 closes a session 30 minutes after its last turn and
      kills its jobs without telling you, so for anything likely to take longer
      use `delegate_task` and have the child run the command and report the exit
      code and log path. A T3 restart also kills jobs.
    - Missing a program? Do not work around it: run it through Nix. Nothing is
      installed permanently.
      - Run with packages:
        `nix shell nixpkgs#ripgrep nixpkgs#tree -c bash -c '<command>'`
      - Find the package that provides a program:
        `nix run github:nix-community/nix-index-database -- --minimal --at-root --whole-name /bin/<program>`
      - Search packages by name or description: `nix search nixpkgs <regex>`
      - Python with libraries:
        `nix shell --impure --expr 'with import (builtins.getFlake "nixpkgs") {}; python3.withPackages (p: [ p.openpyxl ])' -c python3 script.py`
      - Use the project's own toolchain first (`nix develop -c`, or its wrapper
        such as `bin/in-env`). `nixpkgs#` is the latest unstable, so do not use it
        for project builds or checks. If a project needs a program regularly,
        suggest adding it to its flake.
    - Web search: `web_search` queries the private SearXNG only and returns raw
      results; pass `workflow: "auto-summary"` for a Haiku summary. Use
      `fetch_content` to read a page. Pages that need JavaScript are rendered
      by a private Crawl4AI server when that is configured; a "JavaScript-rendered"
      error means it was unavailable or failed. A 403 means the site blocks
      bots. When a page will not load, try in order: the project's vendored
      spec or SDK source, a `raw.githubusercontent.com` URL, `mode: "raw"` for
      APIs and static files, then search snippets. Say which citations you read
      in full and which are snippets only.
    - Codemode: use the `codemode` tool to run independent reads, searches or
      commands in parallel (`Promise.allSettled`), chain dependent calls, or
      filter large output, instead of many separate tool calls. Scripts have no
      default deadline; put `// @options: {"timeout_ms": 120000}` on the first
      line when a call could hang. Use plain tool calls for single edits, and
      bash `background: true` for commands that run for minutes.
  '';

  # Policy loads at startup; unknown keys or invalid values stop the server.
  policy = pkgs.writeText "t3code-policy.json" (
    builtins.toJSON {
      schemaVersion = 1;
      organization = "bepis.lol agent trial";
      settings = {
        # Record-adding defaults must be locked, so the Pi instance is locked.
        "providerInstances.pi" = {
          value = {
            driver = "pi";
            enabled = true;
            config.enabled = true;
          };
          locked = true;
        };
        defaultModelSelection = {
          value = {
            instanceId = "pi";
            model = "default";
          };
          locked = false;
        };
        # Native Claude Code instance: gives T3 the subscription usage display
        # and text generation that does not depend on Pi extensions.
        "providerInstances.claudeAgent" = {
          value = {
            driver = "claudeAgent";
            enabled = true;
            config = {
              enabled = true;
              homePath = claudeCodeDir;
            };
          };
          locked = true;
        };
        # Titles/commit messages default to Codex, which is not allowed here.
        # Pi runs text generation with --no-extensions, so its claude-code
        # provider is unavailable there; use the native Claude instance.
        textGenerationModelSelection = {
          value = {
            instanceId = "claudeAgent";
            model = "claude-haiku-5-5";
          };
          locked = true;
        };
        defaultRuntimeMode = {
          value = "full-access";
          locked = true;
        };
        defaultThreadEnvMode = {
          value = "worktree";
          locked = false;
        };
        worktreesDirectory = {
          value = "/agent/.t3-worktrees";
          locked = false;
        };
        # Pi comes from the Nix pin, not npm.
        enableProviderUpdateChecks = {
          value = false;
          locked = true;
        };
        agentFeedback = {
          value.mode = "off";
          locked = true;
        };
      };
      limits = {
        maxRuntimeMode = "full-access";
        clients = [
          "local-browser"
          "remote"
        ];
        connect = false;
        telemetry = false;
        webhookTasks = false;
        browserCookieImport = false;
        updates.mode = "off";
        providers = {
          allowedDrivers = [
            "pi"
            "claudeAgent"
          ];
          instances.claudeAgent = {
            locked = true;
            binaryPath = lib.getExe claudeCode;
            # Credentials and the usage reader live in the shared Claude config dir.
            environment = [
              {
                name = "CLAUDE_CONFIG_DIR";
                value = claudeCodeDir;
              }
            ];
          };
          instances.pi = {
            locked = true;
            binaryPath = lib.getExe pi;
            # maxRuntimeMode makes launch settings admin-owned: pin what Pi needs.
            environment = [
              {
                name = "PI_CODING_AGENT_DIR";
                value = piDir;
              }
              {
                name = "PI_SKIP_VERSION_CHECK";
                value = "1";
              }
            ];
          };
        };
      };
    }
  );

  # Read-only filesystem view, as for DSH (dsh/main.nix): no /home, broad /run
  # or /var/lib, so private secrets, NFS mounts and privileged sockets stay out.
  root = pkgs.runCommand "t3-service-root" { } ''
    mkdir -p "$out"/{agent,bin,usr/bin,etc/ssl/certs,etc/nix,etc/ssh,etc/fonts,etc/t3code,nix/store,nix/var/nix/daemon-socket,proc,sys,dev/dri,tmp,var/tmp,opt/rocm,var/lib/dsh-agent}
    mkdir -p "$out"/run/{nix/daemon-socket,opengl-driver,opengl-driver-32,systemd/resolve,dsh-git-agent,user,${runtimeDirectory},credentials}
    touch "$out"/etc/{hosts,passwd,group,nsswitch.conf,gitconfig} "$out/etc/t3code/policy.json"
    touch "$out/etc/nix/nix.conf" "$out/etc/ssl/certs/ca-certificates.crt" "$out/etc/fonts/fonts.conf"
    touch "$out"/etc/ssh/{ssh_config,ssh_known_hosts}
    touch "$out/dev/kfd" "$out/dev/dri/renderD128" "$out/dev/dri/renderD129"
    ln -s /run/systemd/resolve/stub-resolv.conf "$out/etc/resolv.conf"
    ln -s ${pkgs.bashInteractive}/bin/bash "$out/bin/bash"
    ln -s ${pkgs.bashInteractive}/bin/sh "$out/bin/sh"
    ln -s ${pkgs.coreutils}/bin/env "$out/usr/bin/env"
  '';
  # Never mount from the store template itself (store optimisation can replace
  # its file entries); copy it to a root-owned, versioned runtime tree.
  runtimeRoot = "/run/t3-agent-roots/${builtins.baseNameOf (toString root)}";
  # LibreOffice's wrapper needs /run/user/<uid>; alias it to the runtime dir.
  userAliasDir = "/run/t3-agent-user-alias";
  rootRules = pkgs.writeText "t3-root.conf" ''
    d /run/t3-agent-roots 0755 root root - -
    d ${userAliasDir} 0755 root root - -
    C ${runtimeRoot} 0555 root root - ${root}
  '';

  # Prints a one-time pairing link to the operator's terminal, never to a log.
  pair = pkgs.writeShellApplication {
    name = "t3-grill-pair";
    runtimeInputs = [ pkgs.util-linux ];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        exec /run/wrappers/bin/sudo "$0" "$@"
      fi
      cd /
      umask 0007
      exec runuser -u ${user} -g agent-workspace -- env -i HOME=${home} PATH=${runtime}/bin \
        T3CODE_HOME=${t3Home} DO_NOT_TRACK=1 \
        ${lib.getExe t3} auth pairing create --base-dir ${t3Home} \
        --base-url https://${cfg.hostname} --ttl 15m --label "''${1:-paired device}"
    '';
  };
in
{
  options.services.t3Trial = {
    enable = lib.mkEnableOption "the T3 Code + Pi trial as the DSH agent identity";
    package = lib.mkOption {
      type = lib.types.package;
      # T3 launches only Pi. Claude Code is available solely to Pi's pinned
      # subscription extension, not as an independent T3 provider driver.
      default = ai.t3code.override { providerPackages = [ pi ]; };
    };
    piPackage = lib.mkOption {
      type = lib.types.package;
      default = ai.pi;
    };
    hostname = lib.mkOption {
      type = lib.types.str;
      default = "t3.bepis.lol";
    };
    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Concrete bind address; non-loopback listeners require an ingress guard.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 3773;
    };
    hpcRouter = {
      enable = lib.mkEnableOption "the HPC llama.cpp router as the `hpc` Pi provider";
      baseUrl = lib.mkOption {
        type = lib.types.str;
        default = "http://hpc-llm.lan:8090/v1";
        description = "Tailnet URL of the router (MagicDNS name of the HPC node).";
      };
      models = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        description = "Pi model entries; ids must match the router's profile aliases.";
        default = [
          {
            id = "qwen3.8-27b-pi";
            name = "Qwen3.8 27B pi-adapted (HPC)";
            reasoning = false;
            contextWindow = 131072;
            maxTokens = 32768;
          }
          {
            id = "inkling-2-mini";
            name = "Inkling 2 Mini (HPC)";
            reasoning = true;
            contextWindow = 131072;
            maxTokens = 32768;
            # The chat template reads reasoning_effort (none..max).
            thinkingLevelMap = {
              off = "none";
              minimal = "minimal";
              low = "low";
              medium = "medium";
              high = "high";
              xhigh = "xhigh";
            };
            compat = {
              supportsReasoningEffort = true;
              thinkingFormat = "openai";
            };
          }
          {
            id = "qwen4-35b-a3b";
            name = "Qwen4 35B-A3B (HPC)";
            reasoning = true;
            contextWindow = 131072;
            maxTokens = 32768;
            # Qwen4 reasoning_effort levels: off, low, high (default), xhigh.
            thinkingLevelMap = {
              off = "off";
              minimal = "low";
              low = "low";
              medium = "high";
              high = "high";
              xhigh = "xhigh";
            };
            compat = {
              supportsReasoningEffort = true;
              thinkingFormat = "openai";
            };
          }
        ];
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        # Shares the identity, NFS egress guard and agent slice set up by DSH.
        assertion = dsh.enable;
        message = "services.t3Trial reuses the DSH trial identity and guards; enable services.dshTrial.";
      }
      {
        assertion = cfg.port != dsh.port;
        message = "T3 and DSH need different ports.";
      }
    ];

    environment.systemPackages = [ pair ];

    systemd.tmpfiles.rules = [
      "d ${t3Home} 0700 ${user} ${user} - -"
      "d ${home} 0700 ${user} ${user} - -"
      "d ${piDir} 0700 ${user} ${user} - -"
      "d ${claudeCodeDir} 0700 ${user} ${user} - -"
      "f ${log} 0600 ${user} ${user} - -"
    ];
    services.logrotate.settings.t3-agent = {
      files = log;
      frequency = "weekly";
      rotate = 4;
      missingok = true;
      notifempty = true;
      copytruncate = true;
      su = "${user} ${user}";
    };

    systemd.services.t3-prepare-root = {
      description = "Prepare the root-owned T3 mount tree";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.systemd}/bin/systemd-tmpfiles --create ${rootRules}";
        # Resolve the system account's allocated UID at activation, not evaluation.
        ExecStartPost = pkgs.writeShellScript "t3-user-runtime-alias" ''
          set -eu
          uid="$(${pkgs.coreutils}/bin/id -u dsh-agent)"
          ${pkgs.coreutils}/bin/ln -sfnT ../${runtimeDirectory} "${userAliasDir}/$uid"
        '';
      };
    };

    systemd.services.${unit} = {
      description = "T3 Code + Pi development agent (trial)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "systemd-tmpfiles-setup.service"
        "t3-prepare-root.service"
        "systemd-resolved.service"
        "dsh-nfs-deny.service"
      ];
      requires = [
        "t3-prepare-root.service"
        "dsh-nfs-deny.service"
        "systemd-resolved.service"
      ];
      environment = {
        HOME = home;
        XDG_RUNTIME_DIR = "/run/${runtimeDirectory}";
        SHELL = "/bin/bash";
        PATH = lib.mkForce "${runtime}/bin";
        T3CODE_HOME = t3Home;
        T3CODE_TERMINAL_SHELL = "/bin/bash";
        T3CODE_TELEMETRY_ENABLED = "false";
        DO_NOT_TRACK = "1";
        PI_CODING_AGENT_DIR = piDir;
        # Keep interactive `claude auth login` and Pi's adapter on the same
        # isolated credential directory.
        CLAUDE_CONFIG_DIR = claudeCodeDir;
        PI_CLAUDE_CODE_CONFIG_DIR = claudeCodeDir;
        PI_SKIP_VERSION_CHECK = "1";
        AGENT_PAGE_OUT_DIR = agentPage.outDir;
        AGENT_PAGE_MAX_BYTES = toString agentPage.maxBytes;
        NIX_REMOTE = "daemon";
        NIX_CONF_DIR = "/etc/nix";
        GIT_CONFIG_NOSYSTEM = "1";
        GIT_CONFIG_GLOBAL = "/etc/gitconfig";
        SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
        NIX_SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      };
      serviceConfig = {
        Type = "simple";
        User = user;
        # As for DSH: keep the shared group on atomically replaced files.
        Group = "agent-workspace";
        UMask = "0007";
        Slice = "agents.slice";
        RootDirectory = runtimeRoot;
        RuntimeDirectory = runtimeDirectory;
        RuntimeDirectoryMode = "0700";
        MountAPIVFS = true;
        WorkingDirectory = home;
        LoadCredential =
          lib.optional hasLocalLlm "local-llm-api-key:${config.sops.secrets."pi/local_llm_api".path}"
          ++ lib.optional hasCrawl4ai "crawl4ai-api-token:${config.sops.secrets."crawl4ai/api-token".path}";
        ExecStart = "${lib.getExe t3} serve --host ${cfg.listenAddress} --port ${toString cfg.port} --base-dir ${t3Home}";
        Restart = "on-failure";
        RestartSec = 5;
        KillMode = "control-group";
        TimeoutStopSec = 30;
        # Startup prints a pairing token: keep output out of the shared journal.
        StandardOutput = "append:${log}";
        StandardError = "append:${log}";
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        ProtectSystem = "strict";
        ProtectHome = false;
        InaccessiblePaths = [
          "-/home"
          "-/root"
        ];
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectProc = "invisible";
        ProcSubset = "all";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = false;
        RestrictRealtime = true;
        # Unlike DSH: user namespaces let T3's headless Chromium keep its own
        # sandbox. The boundary here is secret access, not kernel exposure.
        RestrictNamespaces = false;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        TasksMax = 4096;
        ReadWritePaths = [
          "/agent"
          state
        ];
        BindPaths = [
          "/agent"
          state
        ]
        ++ lib.optionals dsh.gpu [
          "-/dev/kfd"
          "-/dev/dri/renderD128"
          "-/dev/dri/renderD129"
        ];
        BindReadOnlyPaths = [
          # Source stays outside RootDirectory: its own /run/user is masked.
          "${userAliasDir}:/run/user"
          "${agentFontsConf}:/etc/fonts/fonts.conf"
          "${etcSource "dsh-agent/ssh/ssh_config"}:/etc/ssh/ssh_config"
          "${etcSource "dsh-agent/ssh/known_hosts"}:/etc/ssh/ssh_known_hosts"
          "/nix/store"
          "/nix/var/nix/daemon-socket"
          "/run/systemd/resolve"
          "/etc/hosts"
          "/etc/passwd"
          "/etc/group"
          "/etc/nsswitch.conf"
          "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt:/etc/ssl/certs/ca-certificates.crt"
          "/etc/dsh-agent/gitconfig:/etc/gitconfig"
          "/etc/dsh-agent/nix.conf:/etc/nix/nix.conf"
          "${policy}:/etc/t3code/policy.json"
          "${piModels}:${piDir}/models.json"
          "${piSettings}:${piDir}/settings.json"
          "${piWebSearch}:${piDir}/web-search.json"
          "${piAgentsMd}:${piDir}/AGENTS.md"
          "${workshop.skills}:${piDir}/skills"
        ]
        ++ lib.optionals dsh.gpu [
          "-/run/opengl-driver"
          "-/run/opengl-driver-32"
          "-/opt/rocm"
        ];
        DeviceAllow = lib.optionals dsh.gpu [
          "char-drm rw"
          "/dev/kfd rw"
        ];
      };
    };
  };
}
