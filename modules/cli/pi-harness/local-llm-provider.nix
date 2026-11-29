# Pi provider entry for the Grill llama.cpp server. Shared by the primary
# user's Pi and the T3 agent service; only the API key reference differs.
{
  lib,
  localLlm,
  apiKey,
}:
let
  models =
    localLlm.models
    |> lib.mapAttrsToList (
      modelId: model:
      {
        id = modelId;
        name = model.displayName;
        inherit (model)
          contextWindow
          input
          maxTokens
          reasoning
          ;
        cost = {
          input = 0;
          output = 0;
          cacheRead = 0;
          cacheWrite = 0;
        };
      }
      // lib.optionalAttrs model.reasoning {
        thinkingLevelMap = {
          minimal = "low";
          low = "low";
          medium = "medium";
          high = "xhigh";
          xhigh = "xhigh";
          max = "xhigh";
        };
      }
    );
in
{
  baseUrl = localLlm.baseUrl;
  api = "openai-completions";
  inherit apiKey models;
  compat = {
    supportsDeveloperRole = false;
    supportsReasoningEffort = false;
    supportsStrictMode = false;
    maxTokensField = "max_tokens";
    thinkingFormat = "chat-template";
    chatTemplateKwargs = {
      enable_thinking = {
        "$var" = "thinking.enabled";
      };
      reasoning_effort = {
        "$var" = "thinking.effort";
        omitWhenOff = true;
      };
      preserve_thinking = true;
    };
  };
}
