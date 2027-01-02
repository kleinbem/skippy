{
  lib,
  stdenv,
  autoAddDriverRunpath,
  cmake,
  ninja,
  pkg-config,
  gitMinimal,
  patchelf,
  python3,
  shaderc,
  spirv-headers,
  vulkan-headers,
  vulkan-loader,

  skippySrc,
  llamaCppSrc,
  whisperCppSrc,
  pinnedLlamaRev ? null,
  pinnedWhisperRev ? null,
  version,
  llamaCppBuild ? "0",
  cpuAllVariants ? false,

  config,
  cudaSupport ? config.cudaSupport && !vulkanSupport,
  cudaPackages,
  ncclSupport ? cudaSupport && cudaPackages.nccl.meta.available,
  rocmSupport ? config.rocmSupport && !vulkanSupport,
  rocmPackages,
  rocmGpuTargets ? rocmPackages.clr.localGpuTargets or rocmPackages.clr.gpuTargets,
  vulkanSupport ? false,
  metalSupport ? stdenv.hostPlatform.isDarwin && !cudaSupport && !rocmSupport && !vulkanSupport,
}:

let
  actualLlamaRev = llamaCppSrc.rev or null;
  actualWhisperRev = whisperCppSrc.rev or null;

  inherit (lib) cmakeBool cmakeFeature optionals;

  effectiveStdenv = if cudaSupport then cudaPackages.backendStdenv else stdenv;

  backend =
    if cudaSupport then
      "cuda"
    else if rocmSupport then
      "rocm"
    else if vulkanSupport then
      "vulkan"
    else if metalSupport then
      "metal"
    else
      "cpu";

  gpuBackendLib =
    {
      cuda = "libggml-cuda.so";
      rocm = "libggml-hip.so";
    }
    .${backend} or null;
  gpuBackendDir = if cpuAllVariants then "lib/ggml-backends" else "lib";
in
assert lib.assertMsg (
  lib.count lib.id [
    cudaSupport
    rocmSupport
    vulkanSupport
    metalSupport
  ] <= 1
) "skippy-native-runtime: at most one GPU backend may be enabled";
assert lib.assertMsg (
  pinnedLlamaRev == null || actualLlamaRev == null || actualLlamaRev == pinnedLlamaRev
) ''
  skippy-native-runtime: llama-cpp input (${actualLlamaRev}) does not match llama_cpp/upstream.txt (${pinnedLlamaRev}).
  Pass --override-input llama-cpp github:ggml-org/llama.cpp/${pinnedLlamaRev} or update flake.lock.
'';
assert lib.assertMsg (
  pinnedWhisperRev == null || actualWhisperRev == null || actualWhisperRev == pinnedWhisperRev
) ''
  skippy-native-runtime: whisper-cpp input (${actualWhisperRev}) does not match llama_cpp/whisper-upstream.txt (${pinnedWhisperRev}).
  Pass --override-input whisper-cpp github:ggml-org/whisper.cpp/${pinnedWhisperRev} or update flake.lock.
'';
effectiveStdenv.mkDerivation (finalAttrs: {
  pname = "skippy-native-runtime";
  inherit version;

  __structuredAttrs = true;
  strictDeps = true;

  src = llamaCppSrc;

  outputs = [
    "out"
    "dev"
  ];

  nativeBuildInputs = [
    cmake
    gitMinimal
    ninja
    patchelf
    pkg-config
    python3
  ]
  ++ optionals cudaSupport [
    cudaPackages.cuda_nvcc
    autoAddDriverRunpath
  ]
  ++ optionals vulkanSupport [ shaderc ];

  buildInputs =
    optionals cudaSupport (
      with cudaPackages;
      [
        cccl
        cuda_cudart
        libcublas
      ]
      ++ optionals ncclSupport [ nccl ]
    )
    ++ optionals rocmSupport (
      with rocmPackages;
      [
        clr
        hipblas
        rocblas
      ]
    )
    ++ optionals vulkanSupport [
      spirv-headers
      vulkan-headers
      vulkan-loader
    ];

  postPatch = ''
    # Apply the ordered patch queue as scripts/prepare-llama.sh does
    # (core, model_support, generated; `git am --3way`).
    llamaDir=${skippySrc}/llama_cpp
    patchDir=$llamaDir/patches
    queue=()
    for p in "$patchDir"/*.patch; do
      [ -e "$p" ] && queue+=("$p")
    done
    for set in model_support generated; do
      if [ -f "$patchDir/$set/series" ]; then
        while IFS= read -r p || [ -n "$p" ]; do
          p=''${p%$'\r'}
          [[ -z "$p" || "$p" == \#* ]] && continue
          queue+=("$patchDir/$set/$p")
        done < "$patchDir/$set/series"
      fi
    done
    if (( ''${#queue[@]} > 0 )); then
      git init -q
      git add -A
      gitArgs=(-c user.name=nixbld -c user.email=nixbld@localhost -c core.hooksPath=/dev/null -c gc.auto=0)
      git "''${gitArgs[@]}" commit -q --no-gpg-sign -m base
      git "''${gitArgs[@]}" am -q --3way --no-gpg-sign "''${queue[@]}"
      rm -rf .git
    fi

    # llama.cpp reports the commit it was built from; source archives do not carry .git.
    appendToVar cmakeFlags "-DLLAMA_BUILD_COMMIT=$(head -c 7 $llamaDir/upstream.txt)"
  '';

  cmakeFlags = [
    (cmakeBool "GGML_NATIVE" false)
    (cmakeBool "BUILD_SHARED_LIBS" true)
    (cmakeBool "LLAMA_BUILD_TOOLS" false)
    (cmakeBool "LLAMA_BUILD_SERVER" false)
    (cmakeBool "LLAMA_BUILD_APP" false)
    (cmakeBool "LLAMA_BUILD_EXAMPLES" false)
    (cmakeBool "LLAMA_BUILD_TESTS" false)
    (cmakeBool "LLAMA_BUILD_MTMD" true)
    (cmakeBool "MTMD_VIDEO" false)
    (cmakeBool "LLAMA_OPENSSL" false)
    (cmakeFeature "LLAMA_BUILD_NUMBER" finalAttrs.passthru.llamaCppBuild)
    (cmakeBool "GGML_CUDA" cudaSupport)
    (cmakeBool "GGML_HIP" rocmSupport)
    (cmakeBool "GGML_METAL" metalSupport)
    (cmakeBool "GGML_VULKAN" vulkanSupport)
    (cmakeBool "GGML_CPU_ALL_VARIANTS" cpuAllVariants)
    (cmakeBool "GGML_BACKEND_DL" cpuAllVariants)
    (cmakeFeature "SKIPPY_WHISPER_SOURCE_DIR" "${finalAttrs.passthru.whisperCppSrc}")
  ]
  ++ optionals cpuAllVariants [
    (cmakeFeature "GGML_BACKEND_DIR" "${placeholder "out"}/lib/ggml-backends")
  ]
  ++ optionals cudaSupport [
    (cmakeFeature "CMAKE_CUDA_ARCHITECTURES" cudaPackages.flags.cmakeCudaArchitecturesString)
    (cmakeBool "GGML_CUDA_GRAPHS" true)
    (cmakeBool "GGML_CUDA_NCCL" ncclSupport)
  ]
  ++ optionals rocmSupport [
    (cmakeFeature "CMAKE_HIP_COMPILER" "${rocmPackages.clr.hipClangPath}/clang++")
    (cmakeFeature "CMAKE_HIP_ARCHITECTURES" (lib.concatStringsSep ";" rocmGpuTargets))
  ]
  ++ optionals metalSupport [
    (cmakeFeature "CMAKE_C_FLAGS" "-D__ARM_FEATURE_DOTPROD=1")
    (cmakeBool "GGML_METAL_EMBED_LIBRARY" true)
  ];

  # Run scripts/package-native-runtime.sh after runpath fixups so manifest
  # checksums match the final installed binaries.
  preFixup = ''
    packageNativeRuntime() {
      cp -r ${skippySrc} skippy && chmod -R u+w skippy
      ${lib.optionalString (gpuBackendLib != null) ''
        NIX_LDFLAGS+=" -rpath $(patchelf --print-rpath $out/${gpuBackendDir}/${gpuBackendLib})"
      ''}
      ${lib.optionalString cudaSupport ''
        export CUDA_LIBRARY_PATH=${cudaPackages.cuda_cudart}/lib
        export SKIPPY_CUDA_LICENSE_FILE=${cudaPackages.cuda_cudart}/LICENSE
        export LLAMA_STAGE_CUDA_ARCHITECTURES="${cudaPackages.flags.cmakeCudaArchitecturesString}"
      ''}
      ${lib.optionalString rocmSupport ''
        export HIPCC=${rocmPackages.clr}/bin/hipcc
        export LLAMA_STAGE_AMDGPU_TARGETS="${lib.concatStringsSep ";" rocmGpuTargets}"
      ''}
      export SKIPPY_NATIVE_RUNTIME_RANK=1000
      export SKIPPY_NATIVE_RUNTIME_ARCHIVE=0
      mkdir core && cp -P $out/lib/lib*${effectiveStdenv.hostPlatform.extensions.sharedLibrary}* core/
      patchShebangs skippy/scripts
      LLAMA_STAGE_BUILD_DIR=$PWD/core LLAMA_WORKDIR=${finalAttrs.src} \
        bash skippy/scripts/package-native-runtime.sh --backend ${backend} \
          --keep-runpath --no-model-package-tool --out $out/share/mesh-llm/runtimes \
          --id-suffix nix
    }
    postFixupHooks+=(packageNativeRuntime)
  '';

  passthru = {
    inherit backend skippySrc whisperCppSrc llamaCppBuild;
    hostEnvironment = lib.optionalAttrs cudaSupport {
      SKIPPY_CUDA_TOOLKIT_MAJOR = cudaPackages.cudaMajorVersion;
    };
  };

  meta = {
    description = "Patched llama.cpp libraries that Skippy and MeshLLM load for inference (${backend} backend)";
    homepage = "https://github.com/Mesh-LLM/skippy";
    license =
      with lib.licenses;
      [
        mit
        asl20
      ]
      ++ optionals cudaSupport cudaPackages.cuda_cudart.meta.license;
    platforms = lib.intersectLists (lib.platforms.linux ++ lib.platforms.darwin) (
      lib.platforms.x86_64 ++ lib.platforms.aarch64
    );
    badPlatforms =
      optionals (cudaSupport || rocmSupport || vulkanSupport) lib.platforms.darwin
      ++ optionals rocmSupport [ "aarch64-linux" ];
    broken = metalSupport && !effectiveStdenv.hostPlatform.isDarwin;
  };
})
