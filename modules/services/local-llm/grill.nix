{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.localLlm;
  strataCfg = cfg.strata;
  system = pkgs.stdenv.hostPlatform.system;
  llamaPackage = inputs.llama-cpp.packages.${system}.rocm.override {
    rocmGpuTargets = "gfx1030";
    useWebUi = false;
  };
  # audio.cpp's package has no hipBLASLt input, so GEMM uses rocBLAS. That is
  # required here: hipBLASLt ships no gfx1030 kernels.
  audioPackage = inputs.audio-cpp.packages.${system}.rocm.override {
    rocmGpuTargets = [ "gfx1030" ];
  };
  strata = pkgs.callPackage ./strata/package.nix {
    src = inputs.strata;
    version = strataCfg.version;
  };
  modelOwner = "local-llm-model";
  modelGroup = "local-llm-model";
  modelCacheDirectory = "/var/lib/local-llm-models";
  legacyModelCacheDirectory = "/var/cache/llama-cpp/pinned-models";
  strataModelDirectory = "${modelCacheDirectory}/qwen4-35b-a3b";
  swapStateDirectory = "/var/lib/llama-swap";
  credential = "/run/credentials/llama-swap.service/local-llm-api-key";
  modelPath = model: "${modelCacheDirectory}/${model.sha256}-${model.hfFile}";

  llamaCppModels = lib.filterAttrs (_: model: model.engine == "llama-cpp") cfg.models;
  strataModels = lib.filterAttrs (_: model: model.engine == "strata") cfg.models;

  modelManager = pkgs.writeShellApplication {
    name = "local-llm-model-manager";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
    ];
    text = lib.concatMapStringsSep "\n" (model: ''
      (
        export LOCAL_LLM_MODEL_DIRECTORY=${lib.escapeShellArg modelCacheDirectory}
        export LOCAL_LLM_MODEL_REPOSITORY=${lib.escapeShellArg model.hfRepo}
        export LOCAL_LLM_MODEL_REVISION=${lib.escapeShellArg model.hfRevision}
        export LOCAL_LLM_MODEL_FILENAME=${lib.escapeShellArg model.hfFile}
        export LOCAL_LLM_MODEL_SHA256=${lib.escapeShellArg model.sha256}
        export LOCAL_LLM_MODEL_SIZE=${toString model.size}
        export LOCAL_LLM_MODEL_URL=${lib.escapeShellArg "https://huggingface.co/${model.hfRepo}/resolve/${model.hfRevision}/${model.hfFile}"}
        export LOCAL_LLM_MODEL_OWNER=${lib.escapeShellArg modelOwner}
        export LOCAL_LLM_MODEL_GROUP=${lib.escapeShellArg modelGroup}
        ${pkgs.bash}/bin/bash ${./model-manager.sh} "$1"
      )
    '') (lib.attrValues llamaCppModels);
  };
  modelMigration = pkgs.writeShellApplication {
    name = "local-llm-model-migrate";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      install -d -o ${modelOwner} -g ${modelGroup} -m 0750 ${lib.escapeShellArg modelCacheDirectory}
      ${
        llamaCppModels
        |> lib.mapAttrsToList (
          _modelId: model:
          let
            legacy = "${legacyModelCacheDirectory}/${model.sha256}-${model.hfFile}";
            target = modelPath model;
          in
          ''
            if [ -f ${lib.escapeShellArg legacy} ] && [ ! -e ${lib.escapeShellArg target} ]; then
              mv ${lib.escapeShellArg legacy} ${lib.escapeShellArg target}
              chown ${modelOwner}:${modelGroup} ${lib.escapeShellArg target}
              chmod 0440 ${lib.escapeShellArg target}
              echo "Migrated existing pinned model without re-downloading it"
            fi
          ''
        )
        |> lib.concatStringsSep "\n"
      }
    '';
  };

  # Pinned Unsloth UD-Q4_K_XL files and Qwen's draft layer, as in Strata
  # v0.2.29's terminal/strata_control/qwen4_family.py (GGUF_QUANTS,
  # GGUF_PLE_SHARDS, HF_REVISION). Re-check these when bumping Strata.
  strataFiles = {
    ggufRevision = "85a51187d937d87d799be9a10fa30732ee31432c";
    shard1 = {
      name = "Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf";
      remote = "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf";
      size = 24719106144;
      sha256 = "c70ce391c1a6bb464837e52c5c5648292cb48b7ab38fb01b2238ed0676b97cb8";
    };
    shard2 = {
      name = "Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf";
      remote = "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf";
      size = 11520258240;
      sha256 = "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4";
    };
    mtpRevision = "e45bb9529f2e6c3f4c2c91984926a3e1619f296d";
  };

  strataPrepare = pkgs.writeShellApplication {
    name = "local-llm-strata-prepare";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
    ];
    text = ''
      export STRATA_MODEL_DIR=${lib.escapeShellArg strataModelDirectory}
      export STRATA_TOOLS=${lib.escapeShellArg strata.tools}
      export STRATA_PYTHON=${lib.escapeShellArg "${strata.wrappers}/bin/strata-python"}
      export STRATA_VERSION=${lib.escapeShellArg strataCfg.version}
      export STRATA_GGUF_URL_BASE=${lib.escapeShellArg "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/${strataFiles.ggufRevision}"}
      export STRATA_SHARD1_NAME=${lib.escapeShellArg strataFiles.shard1.name}
      export STRATA_SHARD1_REMOTE=${lib.escapeShellArg strataFiles.shard1.remote}
      export STRATA_SHARD1_SIZE=${toString strataFiles.shard1.size}
      export STRATA_SHARD1_SHA256=${strataFiles.shard1.sha256}
      export STRATA_SHARD2_NAME=${lib.escapeShellArg strataFiles.shard2.name}
      export STRATA_SHARD2_REMOTE=${lib.escapeShellArg strataFiles.shard2.remote}
      export STRATA_SHARD2_SIZE=${toString strataFiles.shard2.size}
      export STRATA_SHARD2_SHA256=${strataFiles.shard2.sha256}
      export STRATA_MTP=${lib.boolToString strataCfg.mtp}
      export STRATA_MTP_REPO_URL=${lib.escapeShellArg "https://huggingface.co/Qwen/Qwen4-35B-A3B/resolve/${strataFiles.mtpRevision}/"}
      exec ${pkgs.bash}/bin/bash ${./strata/prepare.sh}
    '';
  };

  # Strata's server run config (terminal/serve/server.py --config). The keys
  # follow what setup.py writes for a GGUF build (setup.install_qwen4); the
  # server turns qwen4_mtp* into `--mtp <rt> --spec K --spec-min-p 0.5`.
  strataRunConfig =
    model:
    {
      exe = lib.getExe strata.engine;
      backend = "hip";
      arch = "qwen4exp_q4_lite";
      # Names the UD-Q4_K_XL build: the server derives MTP and Loop handling from it.
      model_name = "qwen4-35b-a3b-ud-q4_k_xl";
      cwd = "${swapStateDirectory}/strata";
      log = "${swapStateDirectory}/strata/engine.log";
      tokenizer = "${strataModelDirectory}/pack/tokenizer";
      drafting = "off";
      effort = "high";
      thinking = "on";
      ui_thinking_written = "on";
      args = [
        "--pack"
        "${strataModelDirectory}/pack"
        "--native"
        "${strataModelDirectory}/trunk40.gguf"
        "--native-dense-gguf"
        "${strataModelDirectory}/trunk40.gguf"
        "--ple-gguf"
        "${strataModelDirectory}/${strataFiles.shard2.name}"
        "--expert-profile"
        "${strataModelDirectory}/expert-profile-40x256.bin"
        "--expert-cache"
        "auto"
        # Pinned RAM copy of the experts the GPU cache does not hold (the mmap
        # path; the largest single decode gain on an RX 6900 XT). The engine
        # clamps this to available RAM less 4 GiB at start.
        "--resident-budget-gib"
        (toString strataCfg.residentBudgetGiB)
        "--prefill"
        (toString strataCfg.prefill)
        "--vram-reserve-mib"
        (toString strataCfg.vramReserveMib)
        "--kv"
        strataCfg.kv
        # A native pack needs --spec >= 2; the server replaces it when MTP is on.
        "--spec"
        "2"
        "--max-context"
        (toString model.contextWindow)
      ]
      # Strata's 16 GB rule at >= 64K: older KV pages stream to pinned RAM.
      ++ lib.optionals (model.contextWindow >= 65536) [
        "--kv-resident"
        "32768"
      ]
      ++ strataCfg.extraArgs;
      env = strataCfg.environment;
    }
    // lib.optionalAttrs strataCfg.mtp {
      qwen4_mtp = "${strataModelDirectory}/mtp-rt";
      qwen4_mtp_mode = "auto";
      qwen4_mtp_spec = 3;
    };

  llamaCppEntry =
    modelId: model:
    let
      # `--name value` tokens, as the old router preset passed them.
      args =
        lib.cli.toCommandLine
          (name: {
            option = "--${name}";
            sep = null;
            explicitBool = false;
          })
          (
            {
              host = "127.0.0.1";
              port = "\${PORT}";
              model = modelPath model;
              alias = modelId;
              ctx-size = model.contextWindow;
              no-ui = true;
            }
            // model.llamaSettings
          );
    in
    {
      cmd = lib.escapeShellArgs ([ (lib.getExe' llamaPackage "llama-server") ] ++ args);
      proxy = "http://127.0.0.1:\${PORT}";
      checkEndpoint = "/health";
      ttl = cfg.idleSleepSeconds;
      name = model.displayName;
    };

  strataEntry =
    modelId: model:
    let
      runConfig = pkgs.writeText "strata-${modelId}.json" (builtins.toJSON (strataRunConfig model));
    in
    {
      cmd = lib.escapeShellArgs [
        (lib.getExe' strata.wrappers "strata-serve")
        "--engine"
        "strata"
        "--config"
        "${runConfig}"
        "--host"
        "127.0.0.1"
        "--port"
        "\${PORT}"
      ];
      proxy = "http://127.0.0.1:\${PORT}";
      # Answers 200 only once the model is loaded.
      checkEndpoint = "/health";
      ttl = cfg.idleSleepSeconds;
      # The server stops its engine and frees the GPU on SIGTERM.
      unloadTimeout = 60;
      name = model.displayName;
    };

  # Music generation. Models are downloaded and picked in audio.cpp's own UI.
  # llama-swap serves this fixed ID at /audiocpp/ (see specs/audio-grill.md).
  audioEntry = {
    cmd = lib.escapeShellArgs [
      (lib.getExe' audioPackage "audiocpp_server")
      "--ui"
      "--ui-management"
      "--backend"
      "hip"
      "--models-root"
      "${modelCacheDirectory}/audio"
      # Use the shipped specs, not the copy embedded in a downloaded GGUF: that
      # one can predate the server, which then rejects options its own UI sends.
      "--model-spec-override"
      "${audioPackage}/model_specs"
      # The card holds one music model at a time.
      "--max-loaded-models"
      "1"
      "--host"
      "127.0.0.1"
      "--port"
      "\${PORT}"
    ];
    proxy = "http://127.0.0.1:\${PORT}";
    checkEndpoint = "/health";
    ttl = cfg.idleSleepSeconds;
    unloadTimeout = 30;
    name = "audio.cpp";
    # Not an LLM: keep it out of /v1/models.
    unlisted = true;
  };

  swapSettings = {
    # A cold Strata start reads ~36 GB of model files; allow for a cold page cache.
    healthCheckTimeout = strataCfg.loadTimeoutSeconds;
    startPort = 5800;
    sendLoadingState = true;
    apiKeys = [ "\${env.LOCAL_LLM_API_KEY}" ];
    # Every model wants the whole 16 GB card: one runs at a time (the default
    # group swaps), and a request for another model stops the current one.
    models =
      (lib.mapAttrs llamaCppEntry llamaCppModels)
      // (lib.mapAttrs strataEntry strataModels)
      // {
        audiocpp_auto = audioEntry;
      };
  };
  swapConfig = (pkgs.formats.yaml { }).generate "llama-swap.yaml" swapSettings;

  # Reads the API key from the unit credential so it never enters the store.
  swapLauncher = pkgs.writeShellApplication {
    name = "llama-swap-launch";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      LOCAL_LLM_API_KEY=$(<${lib.escapeShellArg credential})
      export LOCAL_LLM_API_KEY
      exec ${lib.getExe pkgs.llama-swap} \
        --listen ${lib.escapeShellArg "${config.hostSpecs.${cfg.serverHost}.tailIP}:${toString cfg.port}"} \
        --config ${swapConfig}
    '';
  };
  systemctl = "/run/current-system/sw/bin/systemctl";
in
{
  options.custom.localLlm.strata = {
    version = lib.mkOption {
      type = lib.types.str;
      default = "0.2.29";
      description = "Strata release of the pinned `strata` flake input (used in receipts).";
    };
    mtp = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Build and use Qwen4's MTP draft layer for speculative decoding.";
    };
    kv = lib.mkOption {
      type = lib.types.enum [
        "fp16"
        "int8"
        "k8v4"
        "q4_0"
      ];
      default = "fp16";
      description = "K/V cache format; fp16 read prompts faster than int8 on gfx1030 (Strata #8438).";
    };
    prefill = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8192;
      description = "Prompt chunk in tokens; 8192 was the knee on gfx1030 (Strata #8438).";
    };
    vramReserveMib = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1536;
      description = "VRAM Strata leaves free: the card also drives the desktop.";
    };
    residentBudgetGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 47;
      description = ''
        `--resident-budget-gib`: the GiB of experts kept in a pinned RAM copy
        (the experts the GPU expert cache does not hold; the remainder is read
        from the GGUF shards through the file cache). This is the mmap path --
        the community RX 6900 XT benchmark shows moving experts into a pinned
        RAM arena is the largest single decode gain (~73 -> ~104 tok/s). 47 is
        Strata's rule (RAM less 17 GB on 64 GB) and is also the clamp ceiling:
        the engine lowers a budget that does not fit the RAM free at start
        (available less 4 GiB headroom), which with the PLE table locked in
        RAM (~10.7 GiB) leaves ~47 GiB.
      '';
    };
    loadTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 900;
      description = "How long llama-swap waits for a model's /health after starting it.";
    };
    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "--pool-workers"
        "5"
      ];
      description = "Extra Strata engine arguments.";
    };
    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      # +3.4 % decode on an RX 6800 XT with output unchanged (Strata #8438).
      default = {
        STRATA_ROUTE_WIN = "1";
      };
      description = "Environment for the Strata engine (STRATA_* switches, docs/AMD_HIP.md).";
    };
  };

  config = {
    users.groups.${modelGroup} = { };
    users.users.${modelOwner} = {
      isSystemUser = true;
      group = modelGroup;
      home = swapStateDirectory;
    };

    systemd.services.local-llm-model-migrate = {
      description = "Adopt the previously verified local model cache";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe modelMigration;
        RemainAfterExit = true;
      };
    };

    systemd.services.local-llm-model-prepare = {
      description = "Prepare pinned llama.cpp models";
      requires = [ "local-llm-model-migrate.service" ];
      wants = [ "network-online.target" ];
      after = [
        "local-llm-model-migrate.service"
        "network-online.target"
      ];
      script = ''
        ${lib.getExe modelManager} prepare
      '';
      serviceConfig = {
        Type = "oneshot";
        User = modelOwner;
        Group = modelGroup;
        StateDirectory = "local-llm-models";
        StateDirectoryMode = "0750";
        TimeoutStartSec = toString cfg.startupTimeoutSeconds;
      };
    };

    systemd.services.local-llm-model-verify = {
      description = "Fully verify pinned llama.cpp models";
      requires = [ "local-llm-model-migrate.service" ];
      after = [ "local-llm-model-migrate.service" ];
      script = ''
        ${lib.getExe modelManager} verify
      '';
      serviceConfig = {
        Type = "oneshot";
        User = modelOwner;
        Group = modelGroup;
        StateDirectory = "local-llm-models";
        StateDirectoryMode = "0750";
        TimeoutStartSec = toString cfg.startupTimeoutSeconds;
      };
    };

    # Downloads (~36 GB) and prepares Qwen4 for Strata (~26 GB more). Not
    # started by boot or rebuilds: run `local-llm prepare-strata` once, and
    # again after bumping Strata.
    systemd.services.local-llm-strata-prepare = {
      description = "Download and prepare Qwen4-35B-A3B for Strata";
      requires = [ "local-llm-model-migrate.service" ];
      wants = [ "network-online.target" ];
      after = [
        "local-llm-model-migrate.service"
        "network-online.target"
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe strataPrepare;
        User = modelOwner;
        Group = modelGroup;
        StateDirectory = "local-llm-models";
        StateDirectoryMode = "0750";
        UMask = "0027";
        TimeoutStartSec = "infinity";
        Nice = 10;
        IOSchedulingClass = "idle";
      };
    };

    # One endpoint for every model: llama-swap starts the server a request's
    # model needs (llama.cpp or Strata), stops the others first, and stops a
    # model's server after idleSleepSeconds without requests.
    systemd.services.llama-swap = {
      description = "llama-swap: on-demand local model servers (llama.cpp and Strata)";
      wantedBy = [ "multi-user.target" ];
      requires = [ "local-llm-model-prepare.service" ];
      wants = [ "tailscaled.service" ];
      after = [
        "local-llm-model-prepare.service"
        "tailscaled.service"
      ];
      environment = {
        HOME = swapStateDirectory;
        XDG_STATE_HOME = swapStateDirectory;
        XDG_CACHE_HOME = "${swapStateDirectory}/cache";
      };
      serviceConfig = {
        Type = "exec";
        ExecStart = lib.getExe swapLauncher;
        User = modelOwner;
        Group = modelGroup;
        SupplementaryGroups = [
          "render"
          "video"
        ];
        LoadCredential = [
          "local-llm-api-key:${config.sops.secrets."pi/local_llm_api".path}"
        ];
        StateDirectory = [
          "llama-swap"
          "llama-swap/strata"
        ];
        StateDirectoryMode = "0750";
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStopSec = "90s";
        # Strata pins its expert arena and streamed KV pages.
        LimitMEMLOCK = "infinity";
        # Strata docs: cap with MemoryMax, never MemoryHigh (which counts the
        # page cache the experts are read from). The cap is a backstop only:
        # it must stay above the resident budget plus the KV, and a cgroup
        # kill is an OOM kill, not the engine's own budget check.
        MemoryMax = "56G";
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [
          swapStateDirectory
          modelCacheDirectory
        ];
        NoNewPrivileges = true;
      };
    };

    # Avoid GPU stalls while the kernel compacts memory the GPU has pinned
    # (Strata and Avalon RDNA reports).
    boot.kernel.sysctl = {
      "vm.compaction_proactiveness" = 0;
      "vm.watermark_boost_factor" = 0;
      "vm.watermark_scale_factor" = 30;
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ cfg.port ];

    # Permit the fleet lifecycle helper to control only these services over SSH.
    security.sudo.extraRules = [
      {
        users = [ config.hostSpec.username ];
        commands =
          map
            (action: {
              command = "${systemctl} ${action} llama-swap.service";
              options = [ "NOPASSWD" ];
            })
            [
              "restart"
              "start"
              "stop"
            ]
          ++ [
            {
              command = "${systemctl} start local-llm-model-verify.service";
              options = [ "NOPASSWD" ];
            }
            {
              command = "${systemctl} start --no-block local-llm-strata-prepare.service";
              options = [ "NOPASSWD" ];
            }
          ];
      }
    ];
  };
}
