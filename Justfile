## Justfile - nim-exec-protocols.
##
## Recipes:
##   * `build` compiles every test module without running it.
##   * `test` runs the test suite (`tests/test_*.nim`), the same files
##     `nimble test` runs and `repro.nim` builds and runs
##     (`tests/test_suite_lists_agree.nim` keeps the three lists equal).
##   * `lint` is `nim check` over the umbrella module, the modules under
##     `src/exec_protocols/`, every test module and every fixture, then:
##       - the JavaScript check: `nim check --backend:js` over the modules a
##         program compiled to JavaScript may import (everything but the
##         reader, which maps files);
##       - the cross-OS check: `nim check --os:windows` and `--os:macosx`
##         over the library modules. Code behind `when defined(windows)` or
##         `when defined(macosx)` (the standard library's file mapping, for
##         one) is not compiled on the host, so without it a module that does
##         not compile for another platform passes every local check and
##         fails first in a consumer's build. `nim check` resolves names and
##         types for the target without a C compiler or the target's headers.
##         The standard library's types differ between Nim versions on
##         Windows, so the check also runs with every `nim` named in
##         `EXEC_PROTOCOLS_EXTRA_NIM` (space-separated paths). The dev shell
##         sets it to the metacraft-labs Nim fork (2.3.1); outside the shell
##         the recipe refuses to run without it rather than check with one
##         compiler alone.
##     Each `nim check` runs alone (one job at a time).
##   * `format` runs `nimpretty` when it is available.
##
## The library needs nothing but the compiler and the standard library. The
## tests also need a cross toolchain to build images for other machines
## (`EXEC_PROTOCOLS_CLANG`, `EXEC_PROTOCOLS_LLD_BIN`,
## `EXEC_PROTOCOLS_LLVM_BIN`) and binutils on `PATH`; the dev shell provides
## all of them, and a test fails when one is missing.
##
## Hermetic flags (`--skipParentCfg --skipUserCfg`) are baked into `nim-flags`
## so every invocation gets the same isolation. That switches off
## `config.nims`, so the recipes state `--path:src` themselves and name their
## own `--nimcache:` under `.nimcache/`, in the layout `config.nims` uses for
## everything else: `.nimcache/<module dir>/<module>_<d|r|check>`.

set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

alias t := test
alias fmt := format

src-paths := "--path:src"
nim-flags := "--skipParentCfg --skipUserCfg --hints:off"
nimcache := ".nimcache"
tests := "test_ids_and_payload test_reader_foreign_images test_reader_scan test_writer_nim_programs test_registry test_harness test_suite_lists_agree"

# Compile every test module without running it.
build:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    : > test-logs/build.log
    for t in {{tests}}; do
      nim c {{nim-flags}} --nimcache:{{nimcache}}/tests/${t}_d {{src-paths}} \
        -o:test-logs/${t} tests/${t}.nim 2>&1 | tee -a test-logs/build.log
    done

# Run the test suite.
test:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    : > test-logs/test.log
    for t in {{tests}}; do
      nim c -r {{nim-flags}} --nimcache:{{nimcache}}/tests/${t}_d {{src-paths}} \
        -o:test-logs/${t} tests/${t}.nim 2>&1 | tee -a test-logs/test.log
    done

# `nim check` over the library, the tests and the fixtures, then the
# JavaScript and cross-OS checks.
lint:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    : > test-logs/lint.log
    library="src/exec_protocols.nim src/exec_protocols/ids.nim src/exec_protocols/payload.nim src/exec_protocols/record.nim src/exec_protocols/writer.nim src/exec_protocols/registry.nim src/exec_protocols/reader.nim"
    jsModules="src/exec_protocols.nim src/exec_protocols/ids.nim src/exec_protocols/payload.nim src/exec_protocols/record.nim src/exec_protocols/writer.nim src/exec_protocols/registry.nim"
    n=0
    for m in $library; do
      n=$((n + 1))
      echo "lint: nim check ${m}" | tee -a test-logs/lint.log
      nim check {{nim-flags}} --nimcache:{{nimcache}}/src/lint${n}_check {{src-paths}} \
        "${m}" 2>&1 | tee -a test-logs/lint.log
    done
    for t in {{tests}}; do
      echo "lint: nim check tests/${t}.nim" | tee -a test-logs/lint.log
      nim check {{nim-flags}} --nimcache:{{nimcache}}/tests/${t}_check {{src-paths}} \
        tests/${t}.nim 2>&1 | tee -a test-logs/lint.log
    done
    # The fixtures are compiled by the tests; check them here too. bad_id.nim
    # must fail to compile, which its test checks, so it is left out.
    for f in tests/fixtures/*.nim; do
      [[ "$f" == tests/fixtures/bad_id.nim ]] && continue
      echo "lint: nim check ${f}" | tee -a test-logs/lint.log
      nim check {{nim-flags}} --nimcache:{{nimcache}}/tests/fixtures/$(basename "$f" .nim)_check \
        {{src-paths}} "${f}" 2>&1 | tee -a test-logs/lint.log
    done
    # The registry's fixtures: those named fail_* must fail to compile,
    # which their tests check, and the vendored_* ones import a copy of the
    # package that only the test makes, so both are left out.
    for f in tests/fixtures/registry/*.nim; do
      case "$(basename "$f")" in fail_*|vendored_*) continue ;; esac
      echo "lint: nim check ${f}" | tee -a test-logs/lint.log
      nim check {{nim-flags}} --nimcache:{{nimcache}}/tests/fixtures/registry/$(basename "$f" .nim)_check \
        {{src-paths}} "${f}" 2>&1 | tee -a test-logs/lint.log
    done
    # The JavaScript check: a program compiled to JavaScript embeds its note.
    for m in $jsModules; do
      echo "lint: nim check --backend:js ${m}" | tee -a test-logs/lint.log
      nim check {{nim-flags}} --backend:js {{src-paths}} "${m}" 2>&1 | tee -a test-logs/lint.log
    done
    # The cross-OS check (see the header). `nim check` exits non-zero on an
    # error, and `pipefail` carries that through `tee`.
    if [[ -z "${EXEC_PROTOCOLS_EXTRA_NIM:-}" ]]; then
      echo "lint: EXEC_PROTOCOLS_EXTRA_NIM is not set, so the cross-OS check" \
        "would run with $(nim --version | head -1) only and miss what a" \
        "newer standard library rejects; run inside the dev shell" \
        "(nix develop), which sets it, or set it to a newer nim" >&2
      exit 1
    fi
    # One nimcache per compiler: two Nim versions do not share one.
    n=0
    for compiler in nim ${EXEC_PROTOCOLS_EXTRA_NIM:-}; do
      n=$((n + 1))
      for os in windows macosx; do
        for m in $library; do
          echo "lint: ${compiler} check --os:${os} ${m}" | tee -a test-logs/lint.log
          "${compiler}" check {{nim-flags}} --os:${os} \
            --nimcache:{{nimcache}}/src/cross${n}_${os}_check {{src-paths}} \
            "${m}" 2>&1 | tee -a test-logs/lint.log
        done
      done
    done

# Format the Nim sources in place with nimpretty, when it is installed.
format:
    #!/usr/bin/env bash
    set -euo pipefail
    if command -v nimpretty >/dev/null 2>&1; then
      find src tests -name '*.nim' -print0 | xargs -0 -n1 nimpretty
    else
      echo "nimpretty not found; skipping" >&2
    fi

# Set the package version (version.txt and exec_protocols.nimble's `version`).
bump-version version:
    printf '%s\n' "{{version}}" > version.txt
    sed -i.bak -e 's/^version       = ".*"$/version       = "{{version}}"/' exec_protocols.nimble
    rm -f exec_protocols.nimble.bak

# Remove test logs, binaries and the nimcache.
clean:
    rm -rf test-logs .nimcache
