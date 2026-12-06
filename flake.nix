{
  description = "nim-exec-protocols - write and read the Executable Protocol Note of a program image";

  inputs = {
    nixos-modules.url = "github:metacraft-labs/devops-modules";
    nixpkgs.follows = "nixos-modules/nixpkgs-unstable";
    flake-parts.follows = "nixos-modules/flake-parts";
    git-hooks.follows = "nixos-modules/git-hooks-nix";
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];

      perSystem =
        { pkgs, system, ... }:
        let
          version = builtins.replaceStrings [ "\n" "\r" ] [ "" "" ] (builtins.readFile ./version.txt);
          # A second, newer Nim for `just lint`'s cross-OS check only: the
          # metacraft-labs/nim fork (Nim 2.3.1 devel). Its standard library
          # differs from 2.2's on Windows, so code that type-checks for
          # Windows with 2.2 can fail with it. It is taken from the reprobuild
          # flake that `nixos-modules` already pins, so this repository
          # defines no second build of it. The main compiler stays nixpkgs'
          # `nim`.
          nimFork = inputs.nixos-modules.inputs.reprobuild.packages.${system}.nim-fork;
          # The cross toolchain the tests build foreign images with: one
          # clang that targets every architecture, its linkers (ld.lld for
          # ELF, ld64.lld for Mach-O, lld-link for PE, wasm-ld for
          # WebAssembly) and the LLVM binary tools (llvm-lipo for universal
          # Mach-O files, llvm-strip, llvm-objcopy, llvm-readelf). The
          # unwrapped clang is used on purpose: the tests compile a
          # freestanding C file that includes no header, for targets this
          # host has no C library for, and the nixpkgs wrapper would add
          # the host's include and library paths.
          llvm = pkgs.llvmPackages;
        in
        {
          # The dev env `repro.nim`'s `devEnv` activates (`useFlakeDevShell()`).
          # It must stand on its own: CI checks this repository out without
          # the workspace around it.
          #
          # `mkShell`'s stdenv supplies the C back-end `nim c` shells out to
          # (gcc on Linux, clang on macOS) and binutils (`readelf`, `strip`,
          # `objcopy`), which the tests use on host images.
          #
          # No shellHook installs git hooks. The rules live in the committed
          # `.pre-commit-config.yaml` (the flake provides the tools, the
          # committed config provides the rules), installed with
          # `prek install`.
          devShells.default = pkgs.mkShell {
            packages = with pkgs; [
              nim
              just
              git
              nodejs
              # pre-commit tooling for the committed config
              prek
              uv
              editorconfig-checker
              nixfmt
              prettier
            ];
            # The further compilers `just lint` runs its cross-OS check with
            # (see the Justfile); the recipe refuses to run without one.
            EXEC_PROTOCOLS_EXTRA_NIM = "${nimFork}/bin/nim";
            # Where the tests find the cross toolchain (see tests/harness.nim).
            EXEC_PROTOCOLS_CLANG = "${llvm.clang-unwrapped}/bin/clang";
            EXEC_PROTOCOLS_LLD_BIN = "${llvm.lld}/bin";
            EXEC_PROTOCOLS_LLVM_BIN = "${llvm.llvm}/bin";
          };

          # The library is source: consumers put `src/` on their Nim path.
          packages.default = pkgs.stdenvNoCC.mkDerivation {
            pname = "nim-exec-protocols";
            inherit version;
            src = ./.;
            dontBuild = true;
            installPhase = ''
              mkdir -p $out
              cp -R src exec_protocols.nimble version.txt README.md LICENSE $out/
            '';
          };
        };
    };
}
