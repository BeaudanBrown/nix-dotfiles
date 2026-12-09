# Strata engine (HIP) and its Python server/preparation tools, built from the
# pinned `strata` flake input. Only the Qwen4-35B-A3B shape (q4_lite) is built.
{
  lib,
  stdenv,
  cmake,
  ninja,
  python3,
  makeWrapper,
  rocmPackages,
  src,
  version,
  gpuTargets ? [ "gfx1030" ],
}:
let
  # Runtime imports of terminal/serve, strata_control and the prep tools.
  python = python3.withPackages (
    ps: with ps; [
      certifi
      jinja2
      jsonschema
      numpy
      pillow
      psutil
      pyyaml
      regex
      requests
      tqdm
      truststore
      zstandard
    ]
  );

  engine = stdenv.mkDerivation {
    pname = "strata-engine";
    inherit version src;
    sourceRoot = "source/engine";

    nativeBuildInputs = [
      cmake
      ninja
      rocmPackages.clr
    ];
    buildInputs = with rocmPackages; [
      clr
      hipblas
      rocblas
    ];

    cmakeFlags = [
      (lib.cmakeBool "STRATA_ENABLE_HIP" true)
      (lib.cmakeBool "STRATA_ENABLE_CUDA" false)
      (lib.cmakeBool "STRATA_BUILD_TESTS" false)
      # AVX2 baseline rather than -march of the build host.
      (lib.cmakeBool "STRATA_PORTABLE" true)
      (lib.cmakeFeature "STRATA_GEOMETRY" "q4_lite")
      (lib.cmakeFeature "CMAKE_BUILD_TYPE" "Release")
      (lib.cmakeFeature "CMAKE_HIP_COMPILER" "${rocmPackages.clr.hipClangPath}/clang++")
      (lib.cmakeFeature "CMAKE_HIP_ARCHITECTURES" (lib.concatStringsSep ";" gpuTargets))
    ];

    env = {
      ROCM_PATH = "${rocmPackages.clr}";
      HIP_DEVICE_LIB_PATH = "${rocmPackages.rocm-device-libs}/amdgcn/bitcode";
    };

    # Only the engine program; the tree also defines many benches and tests.
    ninjaFlags = [ "strata" ];

    installPhase = ''
      runHook preInstall
      install -Dm755 strata $out/bin/strata
      runHook postInstall
    '';

    meta = {
      description = "Strata MoE inference engine (HIP, q4_lite shape)";
      homepage = "https://github.com/Niko1221/Strata";
      license = lib.licenses.mit;
      platforms = [ "x86_64-linux" ];
      mainProgram = "strata";
    };
  };

  # terminal/ in the store; the tools read engine/third_party/strata-gguf-py
  # beside it, so keep that copy too.
  tree = stdenv.mkDerivation {
    pname = "strata-terminal";
    inherit version src;
    dontBuild = true;
    dontConfigure = true;
    installPhase = ''
      runHook preInstall
      mkdir -p $out/engine/third_party
      cp -r terminal $out/terminal
      cp -r engine/third_party/strata-gguf-py $out/engine/third_party/
      rm -rf $out/terminal/tests/__pycache__
      runHook postInstall
    '';
  };

  # `strata-serve` runs the API server; `strata-python` runs the prep tools.
  wrappers = stdenv.mkDerivation {
    pname = "strata-wrappers";
    inherit version;
    dontUnpack = true;
    nativeBuildInputs = [ makeWrapper ];
    installPhase = ''
      makeWrapper ${python}/bin/python3 $out/bin/strata-serve \
        --add-flags ${tree}/terminal/serve/server.py \
        --set PYTHONDONTWRITEBYTECODE 1
      makeWrapper ${python}/bin/python3 $out/bin/strata-python \
        --set PYTHONDONTWRITEBYTECODE 1
    '';
  };
in
{
  inherit
    engine
    tree
    wrappers
    python
    ;
  tools = "${tree}/terminal/tools";
}
