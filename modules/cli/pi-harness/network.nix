{
  inputs,
  lib,
  pkgs,
  config,
  options,
  ...
}:
let
  piHarnessPackage = inputs.pi-harness.packages.${pkgs.stdenv.hostPlatform.system}.default;
  localLlm = config.custom.localLlm;
  hasLocalLlmSecret = lib.hasAttrByPath [ "sops" "secrets" "pi/local_llm_api" ] config;
  localLlmProvider = import ./local-llm-provider.nix {
    inherit lib localLlm;
    apiKey = "!cat ${config.sops.secrets."pi/local_llm_api".path}";
  };
  litellmProvider = {
    baseUrl = "https://litellm.bepis.lol/v1";
    api = "openai-completions";
    apiKey = "!cat ${config.sops.secrets."pi/litellm_api".path}";
    compat = {
      supportsDeveloperRole = false;
      supportsReasoningEffort = true;
      reasoningEffortMap = {
        minimal = "low";
        low = "low";
        medium = "medium";
        high = "high";
        xhigh = "xhigh";
      };
    };
    models = [
      # Conservative client limits, consistent with our existing subscription
      # entries; these are not the upstream models' maximum capacities.
      {
        id = "sub-gpt-6.2-astra";
        api = "openai-responses";
        reasoning = true;
        input = [
          "text"
          "image"
        ];
        contextWindow = 272000;
        maxTokens = 16384;
      }
      {
        id = "sub-gpt-6.2-sol";
        api = "openai-responses";
        reasoning = true;
        input = [
          "text"
          "image"
        ];
        contextWindow = 272000;
        maxTokens = 16384;
      }
      {
        id = "sub-gpt-5.5";
        api = "openai-responses";
        reasoning = true;
        input = [
          "text"
          "image"
        ];
        contextWindow = 272000;
        maxTokens = 16384;
      }
      {
        id = "sub-gpt-5.5-mini";
        api = "openai-responses";
        reasoning = true;
        input = [
          "text"
          "image"
        ];
        contextWindow = 272000;
        maxTokens = 16384;
      }
      {
        id = "sub-gpt-5.3-codex-spark";
        api = "openai-responses";
        reasoning = true;
        contextWindow = 128000;
        maxTokens = 16384;
      }
    ];
  };
  piModelsFile = pkgs.writeText "pi-models.json" (
    builtins.toJSON {
      providers = {
        litellm = litellmProvider;
      }
      // lib.optionalAttrs hasLocalLlmSecret {
        local-llm = localLlmProvider;
      };
    }
  );
  piLocalModelsFile = pkgs.writeText "pi-local-models.json" (
    builtins.toJSON {
      providers.local-llm = localLlmProvider;
    }
  );
  piLocalSettingsFile = pkgs.writeText "pi-local-settings.json" (
    builtins.toJSON {
      lastChangelogVersion = piHarnessPackage.pi.version;
      defaultProvider = "local-llm";
      defaultModel = localLlm.defaultModel;
      defaultThinkingLevel = "low";
      hideThinkingBlock = false;
      compaction = {
        enabled = true;
        reserveTokens = 8192;
        keepRecentTokens = 6000;
      };
      branchSummary.reserveTokens = 6144;
    }
  );
  piLocalAgentDir = "${config.hostSpec.home}/.pi/local-agent";
  piLocal = pkgs.writeShellApplication {
    name = "pi-local";
    text = ''
      export PI_CODING_AGENT_DIR=${lib.escapeShellArg piLocalAgentDir}
      export PI_CODING_AGENT_SESSION_DIR=${lib.escapeShellArg "${config.hostSpec.home}/.pi/agent/sessions"}
      exec ${piHarnessPackage}/bin/pi-r-local \
        --model ${lib.escapeShellArg "local-llm/${localLlm.defaultModel}"} \
        --thinking low \
        --system-prompt ${lib.escapeShellArg "You are a concise coding assistant. Inspect files before editing, make minimal correct changes, use the available tools when needed, and report results briefly."} \
        "$@"
    '';
  };
in
{
  sops.secrets."pi/litellm_api" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = config.hostSpec.username;
    inherit (config.users.users.${config.hostSpec.username}) group;
    mode = "0400";
  };

  sops.secrets."agentgraph/env" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = config.hostSpec.username;
    inherit (config.users.users.${config.hostSpec.username}) group;
    mode = "0400";
  };

  hm.primary.home.file = {
    ".pi/agent/models.json".source = piModelsFile;
  }
  // lib.optionalAttrs hasLocalLlmSecret {
    ".pi/local-agent/models.json".source = piLocalModelsFile;
    ".pi/local-agent/settings.json".source = piLocalSettingsFile;
  };

  environment.systemPackages = lib.optional hasLocalLlmSecret piLocal;

  services.pi-harness = {
    enable = true;
    package = piHarnessPackage;
    # Normal pi and pi-local-only are engineering launchers, not experiments.
    # Keep the separate pi-local -> pi-r-local opt-in above unchanged.
    experiments.piR.enable = false;
    experiments.agentgraph.enable = false;
    agentgraph.environmentFile = config.sops.secrets."agentgraph/env".path;
  }
  // lib.optionalAttrs (lib.hasAttrByPath [ "services" "pi-harness" "lsp" "enable" ] options) {
    lsp.enable = true;
  }
  // lib.optionalAttrs (lib.hasAttrByPath [ "services" "pi-harness" "diagrams" "enable" ] options) {
    diagrams.enable = true;
  }
  // lib.optionalAttrs (lib.hasAttrByPath [ "services" "pi-harness" "playwright" "enable" ] options) {
    playwright.enable = true;
  };
}
