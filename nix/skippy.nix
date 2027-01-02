{
  lib,
  stdenv,
  rustPlatform,
  aws-lc,
  buildPackages,
  curl,
  fetchurl,
  jq,
  makeBinaryWrapper,
  oniguruma,
  onnxruntime,
  openssl,
  pkg-config,
  rocmPackages,
  runCommand,
  versionCheckHook,
  skippy-native-runtime,
  src ? skippy-native-runtime.skippySrc,
  cargoLockFile ? "${src}/Cargo.lock",
}:

let
  runtime = skippy-native-runtime;
  runtimeEnvironment = runtime.hostEnvironment // {
    SKIPPY_NATIVE_RUNTIME_BUNDLE_DIR = "${runtime}/share/mesh-llm/runtimes";
  };
  runtimePrograms = lib.optionals (runtime.backend == "rocm") [ rocmPackages.rocm-smi ];
  gpuRuntime =
    !lib.elem runtime.backend [
      "cpu"
      "metal"
    ];
in
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "skippy";

  __structuredAttrs = true;
  inherit (runtime) version;
  inherit src;

  cargoLock.lockFile = cargoLockFile;

  cargoBuildFlags = [
    "--bin"
    "skippy"
  ];
  buildFeatures = [ "dynamic-native-runtime" ];
  # Run tests in the dev profile without debuginfo so checkPhase skips release LTO.
  checkType = "debug";

  nativeBuildInputs = [
    makeBinaryWrapper
    pkg-config
  ];

  buildInputs = [
    aws-lc
    oniguruma
    onnxruntime
  ]
  ++ lib.optionals (!stdenv.hostPlatform.isDarwin) [ openssl ];

  postPatch = ''
    # Upstream's cargo config routes builds through its own linker drivers.
    rm -f .cargo/config.toml
  '';

  env = {
    CARGO_PROFILE_DEV_DEBUG = 0;
    RUSTONIG_SYSTEM_LIBONIG = true;
    PROTOC = lib.getExe' buildPackages.protobuf "protoc";
    ORT_STRATEGY = "system";
    ORT_LIB_LOCATION = "${lib.getLib onnxruntime}/lib";
    ORT_PREFER_DYNAMIC_LINK = "true";
  };

  __darwinAllowLocalNetworking = true;

  postInstall = ''
    wrapProgram $out/bin/skippy ${
      lib.escapeShellArgs (
        lib.concatLists (
          lib.mapAttrsToList (name: value: [
            "--set-default"
            name
            value
          ]) runtimeEnvironment
        )
        ++ lib.optionals (runtimePrograms != [ ]) [
          "--prefix"
          "PATH"
          ":"
          (lib.makeBinPath runtimePrograms)
        ]
      )
    }
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  passthru = {
    inherit runtime runtimeEnvironment runtimePrograms;
    tests = lib.optionalAttrs (!gpuRuntime) {
      # Serves a small GGUF model offline with the bundled runtime and completes a prompt.
      serve =
        runCommand "skippy-serve"
          {
            nativeBuildInputs = [
              finalAttrs.finalPackage
              curl
              jq
            ];
            model = fetchurl {
              url = "https://huggingface.co/ggml-org/models-moved/resolve/499bc8821c6b12b4e53c5bffcb21ec206f212d81/tinyllamas/stories260K.gguf";
              hash = "sha256-Jwy6G9UQn0LQM1D2BAYCRWBGTbFzwOOH2R8EJtO9JW0=";
            };
            __darwinAllowLocalNetworking = true;
          }
          ''
            export HOME=$TMPDIR/home XDG_CACHE_HOME=$TMPDIR/cache
            # Metal cannot create a command queue in the Darwin build sandbox; use CPU there.
            export GGML_METAL_DEVICES=0
            skippy serve --model "$model" --bind-addr 127.0.0.1:19337 > serve.log 2>&1 &
            pid=$!
            trap '[ -e $out ] || cat serve.log' EXIT
            for i in $(seq 240); do
              curl -fsS http://127.0.0.1:19337/v1/models 2>/dev/null | grep -q '"id"' && break
              kill -0 $pid || { echo "skippy exited before serving" >&2; exit 1; }
              [ $i -lt 240 ] || { echo "skippy listed no model within 2 minutes" >&2; exit 1; }
              sleep 0.5
            done
            id=$(curl -fsS http://127.0.0.1:19337/v1/models | jq -r '.data[0].id')
            curl -fsS http://127.0.0.1:19337/v1/completions -H 'Content-Type: application/json' \
              -d "{\"model\": \"$id\", \"prompt\": \"Once upon a time\", \"max_tokens\": 8}" \
              | jq -e '.choices[0].text | length > 0'
            kill -INT $pid
            timeout 30 tail --pid=$pid -f /dev/null || { echo "skippy did not stop after SIGINT" >&2; exit 1; }
            touch $out
          '';
    };
  };

  meta = {
    description = "Serve a language model locally behind OpenAI- and Anthropic-compatible APIs";
    homepage = "https://github.com/Mesh-LLM/skippy";
    inherit (runtime.meta) platforms badPlatforms;
    license = with lib.licenses; [
      asl20
      mit
    ];
    mainProgram = "skippy";
  };
})
