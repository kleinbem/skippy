{
  lib,
  stdenv,
  rustPlatform,
  aws-lc,
  cacert,
  fetchurl,
  jq,
  oniguruma,
  onnxruntime,
  openssl,
  pkg-config,
  runCommand,
  skippy,
  skippy-native-runtime,
}:

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "skippy-tools";

  __structuredAttrs = true;
  __darwinAllowLocalNetworking = true;
  inherit (skippy-native-runtime) version;
  inherit (skippy) src cargoDeps;

  postPatch = ''
    rm -f .cargo/config.toml
    substituteInPlace crates/skippy-correctness/src/cli.rs \
      --replace-fail '"target/debug/skippy"' '"${lib.getExe skippy}"'
  '';

  buildNoDefaultFeatures = true;
  checkNoDefaultFeatures = true;
  checkType = "debug";

  cargoBuildFlags = [
    "--package"
    "skippy-package-builder"
    "--package"
    "skippy-quantize"
    "--package"
    "llama-spec-bench"
    "--package"
    "skippy-correctness"
  ];

  cargoTestFlags = finalAttrs.cargoBuildFlags;

  nativeBuildInputs = [
    pkg-config
  ];

  # skippy-correctness's cache tests build a reqwest HTTP client that needs CA roots.
  nativeCheckInputs = [ cacert ];

  buildInputs = [
    aws-lc
    oniguruma
    onnxruntime
    skippy-native-runtime
  ]
  ++ lib.optionals (!stdenv.hostPlatform.isDarwin) [ openssl ];

  env = {
    inherit (skippy.env)
      CARGO_PROFILE_DEV_DEBUG
      PROTOC
      RUSTONIG_SYSTEM_LIBONIG
      ORT_STRATEGY
      ORT_LIB_LOCATION
      ORT_PREFER_DYNAMIC_LINK
      ;
    SKIPPY_LLAMA_LINK_MODE = "dynamic";
    SKIPPY_LLAMA_LIB_DIR = "${skippy-native-runtime}/lib";
  };

  # skippy-quantize tests read the quantization table from .deps/llama.cpp.
  preCheck = ''
    mkdir -p .deps
    ln -s ${skippy-native-runtime.src} .deps/llama.cpp
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    for bin in skippy-package-builder skippy-quantize llama-spec-bench skippy-correctness; do
      "$out/bin/$bin" --help > /dev/null
    done
    runHook postInstallCheck
  '';

  passthru.tests = {
    model-tools =
      runCommand "skippy-tools-model-test"
        {
          __darwinAllowLocalNetworking = true;
          nativeBuildInputs = [
            finalAttrs.finalPackage
            jq
          ];
          model = fetchurl {
            url = "https://huggingface.co/ggml-org/models-moved/resolve/499bc8821c6b12b4e53c5bffcb21ec206f212d81/tinyllamas/stories260K.gguf";
            hash = "sha256-Jwy6G9UQn0LQM1D2BAYCRWBGTbFzwOOH2R8EJtO9JW0=";
          };
        }
        ''
          export HOME=$TMPDIR/home
          export GGML_METAL_DEVICES=0
          skippy-package-builder inspect "$model" | jq -e '.tensor_count == 48'
          mkdir "$TMPDIR/out"
          skippy-quantize quantize "$model" "$TMPDIR/out/q8.gguf" Q8_0 --work-dir "$TMPDIR/work"
          shards=("$TMPDIR"/out/*.gguf)
          [ ''${#shards[@]} -eq 1 ]
          skippy-package-builder inspect "''${shards[0]}" | jq -e '.tensor_count == 48'
          skippy-correctness single-step --model "$model" --model-id ggml-org/models:stories260K \
            --split-layer 2 --layer-end 5
          touch $out
        '';
  };

  meta = {
    description = "Model management, benchmarking, and quantization tools for Skippy and MeshLLM";
    homepage = "https://github.com/Mesh-LLM/skippy";
    license = with lib.licenses; [
      asl20
      mit
    ];
    inherit (skippy-native-runtime.meta) platforms;
  };
})
