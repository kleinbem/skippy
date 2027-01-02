{
  description = "Skippy AI inference engine for distributed and local workloads";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    llama-cpp = {
      url = "github:ggml-org/llama.cpp/918fe468dbaae80bcdaf975c1b368023f2578ead";
      flake = false;
    };
    whisper-cpp = {
      url = "github:ggml-org/whisper.cpp/96ec4d9823e9d0211944172da35f9f29134af990";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      llama-cpp,
      whisper-cpp,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = lib.genAttrs systems;

      workspaceVersion =
        (builtins.fromTOML (builtins.readFile ./Cargo.toml)).workspace.package.version;
      pinnedLlamaRev = lib.trim (builtins.readFile ./llama_cpp/upstream.txt);
      pinnedWhisperRev = lib.trim (builtins.readFile ./llama_cpp/whisper-upstream.txt);

      # Narrow the native-runtime source to files that affect llama.cpp patching
      # and runtime packaging so Rust/CI/Nix edits reuse the cached C++ build.
      runtimeSrc = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./Cargo.toml
          ./llama_cpp
          ./scripts
          ./crates/skippy-ffi/src/lib.rs
          ./crates/skippy-gpu-bench/native
        ];
      };

      workspaceSrc = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.difference ./. (
          lib.fileset.unions [
            ./flake.nix
            ./flake.lock
            ./nix
            ./.github
          ]
        );
      };

      overlay = final: _prev: {
        skippy-native-runtime = final.callPackage ./nix/native-runtime.nix {
          skippySrc = runtimeSrc;
          llamaCppSrc = llama-cpp;
          whisperCppSrc = whisper-cpp;
          inherit pinnedLlamaRev pinnedWhisperRev;
          version = workspaceVersion;
        };
        skippy = final.callPackage ./nix/skippy.nix {
          src = workspaceSrc;
          cargoLockFile = ./Cargo.lock;
        };
        skippy-tools = final.callPackage ./nix/skippy-tools.nix { };
      };
    in
    {
      overlays.default = overlay;

      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ overlay ];
          };
        in
        {
          default = pkgs.skippy;
          inherit (pkgs) skippy skippy-native-runtime skippy-tools;
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ overlay ];
          };
        in
        {
          inherit (pkgs) skippy skippy-tools;
          inherit (pkgs.skippy.passthru.tests) serve;
          inherit (pkgs.skippy-tools.passthru.tests) model-tools;
        }
      );

      devShells = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ overlay ];
          };
        in
        {
          default = pkgs.mkShell {
            inputsFrom = [
              pkgs.skippy
              pkgs.skippy-native-runtime
            ];
            packages = with pkgs; [
              cargo
              rustc
              clippy
              rustfmt
              just
              protobuf
              sccache
              lld
            ];
            env = {
              inherit (pkgs.skippy.env)
                PROTOC
                RUSTONIG_SYSTEM_LIBONIG
                ORT_STRATEGY
                ORT_LIB_LOCATION
                ORT_PREFER_DYNAMIC_LINK
                ;
            };
          };
        }
      );
    };
}
