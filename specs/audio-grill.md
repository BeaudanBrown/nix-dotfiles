# Music generation on grill

[audio.cpp](https://github.com/0xShug0/audio.cpp) runs on grill as the
`llama-swap` model `audiocpp_auto` (`modules/services/local-llm/grill.nix`).
`https://audio.bepis.lol` (`modules/hosted-services/audio/nas.nix`) opens its web
UI, tailnet only.

## Use

Open the site, download a model on the Models page (ACE Music v1 Flash, Q8, was
the first one chosen) and generate. Models live in
`/var/lib/local-llm-models/audio` on grill.

## Behaviour

- Opening the site stops the loaded LLM and starts audio.cpp.
- An LLM request made while a generation is running waits for it to finish.
  Between generations it stops audio.cpp.
- audio.cpp stops after `custom.localLlm.idleSleepSeconds` without requests.
  Keep the tab open during a model download: its progress polling is what keeps
  the server running.
- The ID `audiocpp_auto` is fixed: `llama-swap` only serves `/audiocpp/` for it.

## Access

NAS's nginx adds the local LLM API key, so there is no login. It forwards only
to `/audiocpp/`. Anyone on the tailnet can generate, download and delete models.

## Backend

ROCm (`hip`) built for `gfx1030` only, using rocBLAS. Do not add hipBLASLt: it
has no `gfx1030` kernels. To try Vulkan instead, use the input's `vulkan`
package and `--backend vulkan`.

## Upgrades

The version is the tag in the `audio-cpp` flake input.
