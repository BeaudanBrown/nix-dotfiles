# Strata on Grill: integration plan

Status: plan, nothing built yet. Goal: run Qwen4-35B-A3B on Grill's RX 6900 XT
through [Strata](https://github.com/Niko1221/Strata) next to the existing
llama.cpp router (`modules/services/local-llm`), then A/B the two on the same
model and quant.

## Why Strata, and what is known on this card

| Source | Card | Result (UD-Q4_K_XL, MTP) |
|---|---|---|
| Strata #8438 (engine 0.1.74.1, ROCm 7.2) | RX 6800 XT, 5700X, 64 GB | 102 tok/s decode, ~1,890 tok/s prefill, opencode-bench 1.00 over 61 steps |
| Strata bench-results 2026-12-06 (custom patches) | RX 6900 XT, 7800X3D | 104-108 tok/s decode, 2,100-2,450 tok/s prefill |
| llama.cpp mainline (HF discussion 43) | RX 6800 | 45-60 tok/s decode, 700-800 tok/s prefill at 128k |

Caveats that shape the plan:

- Strata lists gfx1030 as **"compiled", not tested** by its maintainers
  (`qwen4_fit.py` engine-pick table). The numbers above are community runs.
- UD-Q6_K_XL faulted the GPU under agentic load on RDNA2 (#8438 section 4).
  Use UD-Q4_K_XL only.
- Grill has a 6-core Zen 2 CPU without AVX-512, and SATA SSDs, not NVMe. Expert
  misses run on the CPU pool, so expect less than the 8-core reports. Keep the
  n-gram table in RAM (the engine's `STRATA_PLE_AUTO_RAM` default when it fits).
- Strata releases daily. Pin a tag and update on purpose.

## Strata's moving parts

1. **Engine** (`engine/`, C++/HIP, CMake >= 3.24). Built for the Qwen4
   shape with `-DSTRATA_GEOMETRY=q4_lite`. HIP deps: `hip`, `hipblas`, `rocblas`
   (hipBLASLt optional; it has no gfx1030 kernels anyway). Everything else is
   vendored under `engine/third_party`. The flags that matter:

   ```
   -DSTRATA_ENABLE_HIP=ON -DSTRATA_ENABLE_CUDA=OFF
   -DCMAKE_HIP_ARCHITECTURES=gfx1030 -DSTRATA_GEOMETRY=q4_lite
   -DSTRATA_BUILD_TESTS=OFF -DCMAKE_BUILD_TYPE=Release
   target: strata
   ```

2. **Server** (`terminal/serve/server.py`, Python 3.10+). It provides an
   OpenAI and Anthropic API with `/health`, API key auth (`--api-key` or
   `$STRATA_API_KEY`), `--host`, `--port` and `--idle-unload`. It reads a JSON
   run config (`exe`, `args`, `env`, `tokenizer`, `model_name`, `backend`,
   `arch`, `qwen4_mtp`) and needs `numpy jinja2 regex pyyaml tqdm requests
   pillow psutil zstandard`. It imports from `terminal/tools`.

3. **Model preparation** (one time, about 62 GB on disk). These are the steps
   `setup.py` runs for a GGUF build (`qwen4_gguf_prepare`,
   `qwen4_gguf_mtp_rt`):

   | Step | Tool | Output |
   |---|---|---|
   | Download shard 1 | Unsloth `UD-Q4_K_XL/...-00001-of-00002.gguf` at rev `85a51187d937d87d799be9a10fa30732ee31432c`, 24,719,106,144 B, sha256 `c70ce391...97cb8` | main weights |
   | Download shard 2 | `...-00002-of-00002.gguf`, 11,520,258,240 B, sha256 `419b9385...0dc4b4` | n-gram (PLE) table |
   | Trunk view | `tools/qwen4_split_gguf.py --gguf shard1 --out trunk40.gguf` | 24.1 GB |
   | Pack | `tools/iq_pack.py --gguf trunk40.gguf --out pack --compat-bf16` | 0.8 GB, includes `tokenizer/` |
   | Expert profile | `tools/qwen4_neutral_profile.py` (uniform 40x256) | `expert-profile-40x256.bin` |
   | MTP drafter | `tools/mtp_fetch.py` -> `mtp_pack.py --experts q8_0` -> `mtp_rt.py` (range-fetches Qwen's BF16 `mtp.*` tensors) | `mtp-rt/`, 923 MiB |

   Copy the exact hashes from `terminal/strata_control/qwen4_family.py` at the
   pinned tag (`GGUF_QUANTS`, `GGUF_PLE_SHARDS`).

## Proposed Nix layout

```
modules/services/strata/
  grill.nix          # options, packages, prepare + serve units (Grill only)
  run-config.nix     # builds the server's JSON run config from options
  prepare.sh         # idempotent model preparation, receipts like model-manager.sh
```

### Packages (in `grill.nix`, or `pkgs/strata/` if reused)

- **`strataSrc`:** a non-flake input
  `strata = { url = "github:Niko1221/Strata/v0.2.29"; flake = false; }`.
  The repo's own `tools/nix/flake.nix` is a CUDA-only dev shell, so it is no
  use here.
- **`strataEngine`:** a `stdenv.mkDerivation` with
  `sourceRoot = "source/engine"`.
  - `nativeBuildInputs`: `cmake ninja rocmPackages.clr`
  - `buildInputs`: `rocmPackages.{clr,hipblas,rocblas}`
  - Set `CMAKE_HIP_COMPILER` to `${rocmPackages.clr}/bin/clang++`, or to the
    LLVM in `rocmPackages`; check which one CMake's HIP language accepts.
  - Install `bin/strata` with its `BUILD.json` if one is produced.
  - Use the same ROCm (7.2.4) as Grill's `rocmPackages`. Strata's RDNA2
    reports ran on ROCm 7.2.
- **`strataTerminal`:** a copy of `terminal/` into the store, plus a
  `python3.withPackages` with the server's deps. Wrap `server.py`, and the
  prep tools, with it.
- **Risk to check first:** the server writes beside itself (`ROOT/tmp`,
  logs, `lastrun`). If it refuses a read-only `ROOT`, run from a copy synced
  into the service's `StateDirectory` on start (`rsync --delete` from the store
  path) rather than patching upstream.

### Units

- **`strata-model-prepare.service`** (oneshot, network, `User=local-llm-model`):
  - Download both shards with pinned sha256 and size. Generalise
    `local-llm/model-manager.sh` to a list of files, or reuse it per file.
    Share the shard files with llama.cpp: the same pinned files serve
    both engines.
  - Run split, pack, profile and the MTP chain only when their outputs are
    missing or the inputs' receipts changed. Write receipts like the existing
    manager does.
  - Store in `/var/lib/local-llm-models/qwen4-35b-a3b/`.
- **`strata-qwen4.service`:**
  - **Startup:** `requires`/`after` the prepare unit. Not `wantedBy` anything
    during the trial; start it by hand.
  - **Command:** `server.py --engine strata --config <run-config.json> --host
    <tailIP> --port 18081`, with the API key read from `LoadCredential` into
    `$STRATA_API_KEY` by a small wrapper. Reuse `pi/local_llm_api`.
  - **GPU access:** `SupplementaryGroups = render video local-llm-model`,
    `DeviceAllow` for `/dev/kfd` and `/dev/dri/*`.
  - **Memory limits:** `LimitMEMLOCK = infinity` for the pinned expert arena
    and KV. Use `MemoryMax`, never `MemoryHigh` (Strata docs: `MemoryHigh` counts
    the page cache it reads from).
  - **Mutual exclusion:** `conflicts = [ "llama-cpp.service" ]`, and add the
    reverse on llama-cpp. Both engines want the whole 16 GB card, so starting
    one stops the other. Strata's `--before-load` hook is an alternative later.
- **Firewall:** open 18081 on `tailscale0`, and add it to
  `custom.ports.reserved`.
- **`local-llm` CLI:** add `--engine strata|llama` (or `local-llm strata up|down`),
  plus sudo rules for the new unit as for llama-cpp.

### Run config (first cut, from `qwen4_family.GGUF_RUN_ARGS` and #8438)

```json
{
  "exe": "<strataEngine>/bin/strata",
  "backend": "hip",
  "arch": "qwen4exp_q4_lite",
  "model_name": "qwen4-35b-a3b",
  "tokenizer": "<models>/qwen4-35b-a3b/pack-UD-Q4_K_XL/tokenizer",
  "qwen4_mtp": "<models>/qwen4-35b-a3b/mtp-rt",
  "args": [
    "--pack", "<models>/qwen4-35b-a3b/pack-UD-Q4_K_XL",
    "--native", "<models>/qwen4-35b-a3b/trunk40.gguf",
    "--native-dense-gguf", "<models>/qwen4-35b-a3b/trunk40.gguf",
    "--ple-gguf", "<models>/qwen4-35b-a3b/Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf",
    "--expert-profile", "<models>/qwen4-35b-a3b/expert-profile-40x256.bin",
    "--expert-cache", "auto",
    "--resident-budget-gib", "44",
    "--prefill", "8192",
    "--max-context", "131072",
    "--kv", "fp16",
    "--vram-reserve-mib", "1536"
  ],
  "env": {
    "STRATA_HIP_PROMPT_F16": "1",
    "STRATA_ROUTE_WIN": "1"
  },
  "idle_unload_s": 900
}
```

Notes on these settings:

- **`--resident-budget-gib` is mandatory.** With `--expert-cache auto` and no
  budget the engine loads *every* expert into a resident, pinned arena (about
  50 GiB for this quant). On a 64 GB desktop that ends in `SIGABRT` under
  memory pressure (seen 2026-12-09: 39.6 GiB resident, ~20 GiB free). Strata's
  own setup never does this: `docs/UNSLOTH_Q4.md` gives every Unsloth UD quant
  a budget of RAM less 17 GB (47 on 64 GB), the rest read from the shards via
  the file cache. Grill starts at 44 (a desktop runs the Hyprland session and
  T3). The engine lowers a budget to available-RAM − 4.25 GiB at start. A
  bigger budget was faster in Strata's measurements (24/32/40/47), so raise it
  once idle RAM is measured.
- **`--kv fp16`:** beats int8 on prefill on gfx1030 (#8438). A 128k context
  is about 2.5 GiB.
- **`--prefill 8192`:** this is the knee; 1024 is 30% slower.
- **`--vram-reserve-mib`:** must cover the desktop on the same card (about
  0.9 GB in use now). Strata warns that amdgpu otherwise evicts the compositor.
- **MTP and the run config:** how `qwen4_mtp` becomes engine flags
  (`--mtp <rt> --spec 3`) is decided by the server's `drafting` module. Confirm
  the key name at the pinned tag before trusting this config.
- **Tuning switches to try later, one at a time:**
  - `STRATA_SELECT_SIMT=1` (+7% at 128k on RDNA2)
  - `STRATA_HC_PERSIST=1`
  - `--pool-workers 5`
  - `HSA_USERPTR_FOR_PAGED_MEM=0` and `GPU_PINNED_MIN_XFER_SIZE=1048576`, if
    verify timeouts appear

### Host settings

- `boot.kernel.sysctl`: `vm.compaction_proactiveness = 0`,
  `vm.watermark_boost_factor = 0`, `vm.watermark_scale_factor = 30`. These
  avoid GPU stalls while the kernel moves pinned pages (Avalon's and
  Strata's RDNA reports).
- Check free space on the models filesystem for about 62 GB, plus the
  existing 14 GB Qwen3.8 file.

### Pi

Add a second model to the provider in
`modules/cli/pi-harness/local-llm-provider.nix`: id
`qwen4-35b-a3b-strata`, base URL `http://<tailIP>:18081/v1`, contextWindow
131072, `reasoning = true`.

- **Thinking-level mapping:** Qwen4 takes `reasoning_effort` `xhigh`, `high`,
  `low` and `off`. Map `minimal`/`low` -> `low`, `medium`/`high` -> `high`,
  `xhigh`/`max` -> `xhigh`.
- **Request format:** Strata's server reads `chat_template_kwargs` and
  `reasoning_effort`, and returns `reasoning_content`. Check that it honours
  `preserve_thinking`.

## Phases

1. **Build only.**
   - Add the input and the `strataEngine` and `strataTerminal` packages.
   - Validate with `nix eval` of the drv path.
   - The user runs a targeted `nix build` of the engine: it is a large HIP
     build, so expect tens of minutes on 12 cores.
   - Gate: `strata --version` runs on Grill and reports gfx1030.
2. **Prepare.** Run the prepare unit and check the receipts and sizes against
   `qwen4_family.py`.
3. **Serve by hand.**
   - `systemctl start strata-qwen4`. Check `/health`, then send one chat with
     tools and one with thinking on.
   - Watch the log for `expert cache` slot counts, `PLE` in RAM and the MTP
     drafter being loaded.
4. **A/B.**
   - Use the same UD-Q4_K_XL files. Run `terminal/tools/strata_bench.py`
     against both endpoints (it speaks the OpenAI API), at 4k, 16k and 64k
     prompts plus the agent-session suite.
   - Run a real Pi session on each. Record the results in this file.
   - Also record llama.cpp at its best (expert cache plus MTP) so the
     comparison is fair.
5. **Decide.** Keep one engine as the default. Optionally try the RDNA2
   patch set ([unixyo/strata-rdna2-gfx1030-recipe](https://github.com/unixyo/strata-rdna2-gfx1030-recipe),
   7 patches, 104-108 tok/s on a 6900 XT) as `patches` on `strataEngine`, but
   only after stock Strata is measured.

## Open questions

- Does `server.py` run from a read-only store path? (Phase 1 check.)
- Does the engine's CMake find HIP from nixpkgs' split ROCm packages, or does
  it need the `/opt/rocm`-style `symlinkJoin` Grill already makes?
- Does Strata's own `setup.py --gguf-dir ... --no-start --build` give the
  same prepared files? If so, use it once as a reference to diff against
  the Nix-driven preparation.
- Should the 2080 Ti later run a second, CUDA Strata engine? Strata can't mix
  vendors in one model, so it would be a separate server.

## Findings from field reports (do not re-litigate)

- **KV format: keep `fp16`, not `int8`.** Strata #8438 (RX 6800 XT, gfx1030,
  UD-Q4_K_XL, 264K context) measured `--kv fp16` as **+6.7% prefill at 4.6K and
  +10.4% at 18.3K over `--kv int8`, decode unchanged**. The community RX 6900 XT
  benchmark used int8 for RAM savings, but #8438 shows fp16 KV at 256K is only
  ~5 GiB of pinned RAM and a ~60 GiB box affords it. int8 is a prefill penalty on
  this card, not a win. The real RAM lever at 256K with the PLE table locked is
  the expert budget, not the KV format.
- **rocBLAS tuning table: do not ship it.** #8438 §3 shows the gfx1030 table
  Strata ships has a `-dirty` commit suffix the engine's runtime never matches,
  so it can never load; and a valid locally-generated table moved prefill by
  ±0.7% (inside run-to-run noise). On gfx1030 the table is dead weight, valid or
  not. hipBLASLt is unavailable on this architecture (no Tensile library ships).
- **`--prefill 8192` is the knee** on gfx1030 (#8438 §2): 1024 is −30%, 16384
  adds nothing. We already use 8192.
- **`STRATA_ROUTE_WIN=1` helps on RDNA2** (+3.4% decode, #8438 §6). We already set it.
- **256K context is the trained-context ceiling** for this model (the engine
  warns past 262144 without rope scaling); no YaRN/rope flags are needed at 256K.
