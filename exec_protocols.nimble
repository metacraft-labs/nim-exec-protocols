# The version is written here as a literal, not read from version.txt:
# Nimble evaluates this file from its own working directory, and again in
# the installed copy of the package, which holds only `src/` and this file.
# `just bump-version` writes both; test_suite_lists_agree checks they agree.
version       = "0.1.0"
author        = "Metacraft Labs"
description   = "Write and read the Executable Protocol Note: the list of machine protocols a program answers, carried in its own file and read without running it."
license       = "Apache-2.0"
srcDir        = "src"
skipDirs      = @["tests"]

# Nothing beyond the compiler and the standard library: a standard library
# vendors this package, so it can depend on no other package. The tests
# also use a cross toolchain (clang and lld), which they find through the
# environment the dev shell sets (see tests/harness.nim).
requires "nim >= 2.0.0"

task test, "Run the test suite":
  for t in ["test_ids_and_payload", "test_reader_foreign_images",
            "test_reader_scan", "test_writer_nim_programs",
            "test_registry", "test_harness", "test_suite_lists_agree"]:
    exec "nim c -r --hints:off tests/" & t & ".nim"
