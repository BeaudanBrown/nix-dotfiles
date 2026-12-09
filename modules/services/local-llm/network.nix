{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.localLlm;
  llamaCppModels = lib.filter (model: model.engine == "llama-cpp") (lib.attrValues cfg.models);
  modelType = lib.types.submodule {
    options = {
      displayName = lib.mkOption {
        type = lib.types.str;
        description = "Human-readable model name shown by Pi.";
      };
      engine = lib.mkOption {
        type = lib.types.enum [
          "llama-cpp"
          "strata"
        ];
        default = "llama-cpp";
        description = ''
          Inference server llama-swap starts for this model. `strata` models
          take their files and settings from the Strata module on the server.
        '';
      };
      hfRepo = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Hugging Face repository containing the GGUF (llama-cpp models).";
      };
      hfFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "GGUF filename within the Hugging Face repository (llama-cpp models).";
      };
      hfRevision = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9a-f]{40}");
        default = null;
        description = "Immutable Hugging Face repository commit containing the GGUF (llama-cpp models).";
      };
      sha256 = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9a-f]{64}");
        default = null;
        description = "Expected Hugging Face LFS SHA-256 for the GGUF bytes (llama-cpp models).";
      };
      size = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = "Expected GGUF byte size from Hugging Face LFS metadata (llama-cpp models).";
      };
      contextWindow = lib.mkOption {
        type = lib.types.ints.positive;
        description = "Context window advertised to Pi and configured in the inference server.";
      };
      maxTokens = lib.mkOption {
        type = lib.types.ints.positive;
        description = "Maximum output tokens advertised to Pi.";
      };
      reasoning = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether Pi should expose thinking controls for the model.";
      };
      thinkingLevelMap = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {
          minimal = "low";
          low = "low";
          medium = "medium";
          high = "xhigh";
          xhigh = "xhigh";
          max = "xhigh";
        };
        description = "Pi thinking level -> the model's `reasoning_effort` word.";
      };
      input = lib.mkOption {
        type = lib.types.listOf (
          lib.types.enum [
            "text"
            "image"
          ]
        );
        default = [ "text" ];
        description = "Input modalities advertised to Pi.";
      };
      llamaSettings = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
        description = ''
          Additional llama-server command-line settings for this model. On/off
          switches (`--jinja`) take `true`; options with a value take a string
          or number (`flash-attn = "on"`).
        '';
      };
    };
  };

  localLlm = pkgs.writeShellApplication {
    name = "local-llm";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
      pkgs.openssh
    ];
    text = ''
      export LOCAL_LLM_API_KEY_FILE=${lib.escapeShellArg config.sops.secrets."pi/local_llm_api".path}
      export LOCAL_LLM_BASE_URL=${lib.escapeShellArg cfg.baseUrl}
      export LOCAL_LLM_DEFAULT_MODEL=${lib.escapeShellArg cfg.defaultModel}
      export LOCAL_LLM_HEALTH_URL=${lib.escapeShellArg cfg.healthUrl}
      export LOCAL_LLM_IS_SERVER=${
        lib.escapeShellArg (lib.boolToString (config.networking.hostName == cfg.serverHost))
      }
      export LOCAL_LLM_SERVER_HOST=${lib.escapeShellArg cfg.serverHost}
      export LOCAL_LLM_START_TIMEOUT_SECONDS=${toString cfg.startupTimeoutSeconds}
      exec ${pkgs.bash}/bin/bash ${./local-llm.sh} "$@"
    '';
  };
in
{
  options.custom.localLlm = {
    serverHost = lib.mkOption {
      type = lib.types.str;
      default = "grill";
      description = "Fleet hostname that serves local models.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 18080;
      description = "Tailnet llama-swap API port.";
    };
    idleSleepSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 900;
      description = "Seconds without requests before llama-swap stops a model's server and frees the GPU.";
    };
    startupTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3600;
      description = "Maximum startup time including a first pinned-model download.";
    };
    defaultModel = lib.mkOption {
      type = lib.types.str;
      default = "qwen3.8-27b";
      description = "Logical model ID used by the warm-up command.";
    };
    models = lib.mkOption {
      type = lib.types.attrsOf modelType;
      description = "Models served by Grill's llama-swap and exposed through Pi and T3.";
      default = {
        "qwen3.8-27b" = {
          displayName = "Qwen3.8 27B on Grill";
          hfRepo = "unsloth/Qwen3.8-27B-GGUF";
          hfFile = "Qwen3.8-27B-UD-IQ4_XS.gguf";
          hfRevision = "4ca720788d1e01f1bff70c033e0d0028fd02e502";
          sha256 = "40fac4050e940397dbf13087afd50f4734a11805bf9d65ef8ddd7483470e6199";
          size = 14252845984;
          contextWindow = 40960;
          maxTokens = 16384;
          reasoning = true;
          input = [ "text" ];
          llamaSettings = {
            cache-type-k = "q8_0";
            cache-type-v = "q8_0";
            flash-attn = "on";
            jinja = true;
            n-gpu-layers = "all";
            no-mmproj = true;
            parallel = 1;
            reasoning-format = "deepseek";
            reasoning-preserve = true;
          };
        };
        "qwen4-35b-a3b" = {
          displayName = "Qwen4 35B-A3B on Grill (Strata)";
          engine = "strata";
          contextWindow = 262144;
          maxTokens = 32768;
          reasoning = true;
          input = [ "text" ];
          # Qwen4 takes off | low | high | xhigh.
          thinkingLevelMap = {
            minimal = "low";
            low = "low";
            medium = "high";
            high = "high";
            xhigh = "xhigh";
            max = "xhigh";
          };
        };
      };
    };
    baseUrl = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "OpenAI-compatible Tailnet endpoint.";
    };
    healthUrl = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "Tailnet llama-swap health endpoint.";
    };
  };

  config = {
    assertions = [
      {
        assertion = lib.hasAttr cfg.defaultModel cfg.models;
        message = "custom.localLlm.defaultModel must name an entry in custom.localLlm.models";
      }
      {
        assertion = lib.all (
          model:
          lib.all (field: model.${field} != null) [
            "hfRepo"
            "hfFile"
            "hfRevision"
            "sha256"
            "size"
          ]
        ) llamaCppModels;
        message = "custom.localLlm.models: llama-cpp models need hfRepo, hfFile, hfRevision, sha256 and size";
      }
      {
        assertion = lib.all (
          model: model.hfFile == null || builtins.match "[A-Za-z0-9._-]+" model.hfFile != null
        ) llamaCppModels;
        message = "custom.localLlm.models.*.hfFile must be one portable GGUF basename";
      }
      {
        assertion = lib.all (
          model: model.hfRepo == null || builtins.match "[A-Za-z0-9._-]+/[A-Za-z0-9._-]+" model.hfRepo != null
        ) llamaCppModels;
        message = "custom.localLlm.models.*.hfRepo must be one portable owner/repository pair";
      }
      {
        assertion = config.hostSpecs.${cfg.serverHost}.tailIP != "";
        message = "custom.localLlm.serverHost must have a Tailnet IP in hostSpecs";
      }
    ];

    custom.localLlm = {
      baseUrl = "http://${config.hostSpecs.${cfg.serverHost}.tailIP}:${toString cfg.port}/v1";
      healthUrl = "http://${config.hostSpecs.${cfg.serverHost}.tailIP}:${toString cfg.port}/health";
    };

    custom.ports.reserved = [ cfg.port ];

    sops.secrets."pi/local_llm_api" = {
      sopsFile = lib.custom.sopsFileForModule __curPos.file;
      owner = config.hostSpec.username;
      inherit (config.users.users.${config.hostSpec.username}) group;
      mode = "0400";
    };

    environment.systemPackages = [ localLlm ];
  };
}
