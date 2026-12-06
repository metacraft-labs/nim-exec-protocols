## test_registry: the program's one note, shared by the libraries that
## answer protocols on its first argument (``exec_protocols/registry``).
##
## The registry works at compile time, so most cases are programs: the
## fixtures in ``tests/fixtures/registry/`` are an owner (``owner_lib``,
## which claims the note when imported and writes it later, as an
## entry-point library does), a library that answers a protocol itself
## (``contrib_lib``, which writes the note when no owner claimed it, as a
## command-line library does), a library that answers a protocol from its
## own start-up code (``startup_lib``, as a test framework does in a
## test-only program), and programs that use them in each order.
## They are built with the compiler that runs this test, and their notes are
## read back from the binaries with this package's reader; the programs that
## must not compile are compiled and their messages checked. The fixture
## libraries are real users of the API, not stand-ins for one: the API's
## users live in other repositories.
##
## Registration and its de-duplication are also checked in this module's own
## compile.
##
## Negative controls: two copies of the registry whose cache keys differ
## (the copy edited by the test) do not share it, and the program then
## carries two notes, which shows that the vendored case's single note
## comes from the shared keys. The same program whose start-up library does
## not say it answers at start-up (a ``-d:`` of the fixture's) compiles,
## its note taken over by the owner, which shows that the refusal comes
## from ``answersAtStartup``; that is also how a copy of the registry from
## before ``answersAtStartup`` behaves.

import std/[os, strutils, unittest]
import exec_protocols
import ./harness

const fixtures = testsDir / "fixtures" / "registry"

proc register(): tuple[ids: seq[string]; owner: string; written: bool]
    {.compileTime.} =
  addProgramProtocol(testProtocol, "the test")
  addProgramProtocol(completeRequestProtocol, "the test")
  addProgramProtocol(testProtocol, "another library")
  (programProtocols(), programNoteOwner(), noteWritten())

const registered = register()

# The two helpers below are templates, not procedures: `check` marks the
# running test as failed only where it expands inside the test's body; in a
# procedure it sets the process's exit code and the test still reads OK.

template oneNote(image: string): seq[string] =
  ## The ids of ``image``'s note; fails the test unless it carries exactly
  ## one note.
  block:
    let p = readExecProtocols(image)
    checkpoint image
    check p.documents.len == 1
    check p.diagnostics.len == 0
    check not p.foundByScan
    p.ids

template compileFails(name: string): string =
  ## Compiles the fixture ``name`` expecting the compile to stop; returns
  ## the compiler's output.
  block:
    let r = compileNimFails(fixtures / (name & ".nim"), "registry-" & name)
    checkpoint r.output
    check r.code != 0
    check not r.timedOut
    r.output

proc vendoredCopy(dir: string; keySuffix = "") =
  ## Copies the package's writer modules to ``dir/vendored/exec_protocols``,
  ## a package of its own (``vendored.nimble``), as a standard library that
  ## vendors the package keeps them. ``keySuffix`` changes the copy's cache
  ## keys (the negative control).
  let target = dir / "vendored" / "exec_protocols"
  createDir(target)
  writeFile(dir / "vendored" / "vendored.nimble",
    "version = \"0.0.0\"\nauthor = \"test\"\ndescription = \"copy\"\n" &
    "license = \"Apache-2.0\"\n")
  for m in ["ids", "payload", "record", "writer", "registry"]:
    var text = readFile(srcDir / "exec_protocols" / (m & ".nim"))
    if keySuffix.len > 0:
      text = text.replace("\"exec_protocols.registry.", "\"exec_protocols" &
        keySuffix & ".registry.")
    writeFile(target / (m & ".nim"), text)
  for f in walkFiles(fixtures / "*.nim"):
    copyFile(f, dir / extractFilename(f))

suite "registration":

  test "ids are listed in the order added, a repeated id once":
    check registered.ids == @[testProtocol, completeRequestProtocol]

  test "no owner and no note until a library claims or writes one":
    check registered.owner == ""
    check not registered.written

  test "the registry's names leave the record's owner name usable":
    # `noteOwner` is the record's owner name (``exec_protocols/record``);
    # the registry's reader is `programNoteOwner`, so a program that
    # imports the whole package can still name either.
    check noteOwner == "EXECPROTO"
    const owner = noteOwner
    check owner.len == 9

suite "one note, in either order":

  test "owner imported first: one note lists its ids and the library's":
    check oneNote(compileNim(fixtures / "owner_first.nim", "owner_first")) ==
      @[completeRequestProtocol, testProtocol]

  test "library first, owner adds nothing: the written note is the one note":
    check oneNote(compileNim(fixtures / "contrib_first.nim",
      "contrib_first")) == @[completeRequestProtocol]

  test "C++ and JavaScript backends":
    check oneNote(compileNim(fixtures / "owner_first.nim", "owner_first_cpp",
      backend = "cpp")) == @[completeRequestProtocol, testProtocol]
    let script = compileNim(fixtures / "contrib_first.nim",
      "contrib_first_js", backend = "js")
    let p = readExecProtocols(script)
    check p.documents.len == 1
    check p.ids == @[completeRequestProtocol]

  test "the owner imported before a library that answers at start-up":
    check oneNote(compileNim(fixtures / "startup_owner_first.nim",
      "startup_owner_first")) == @[testProtocol]

  test "two copies of the registry in one program share it":
    let dir = buildDir("registry-vendored-src")
    vendoredCopy(dir)
    check oneNote(compileNim(dir / "vendored_program.nim",
      "vendored_program")) == @[completeRequestProtocol, testProtocol]

suite "the compile stops":

  test "the owner would add an id to a note already written":
    let o = compileFails("fail_contrib_first")
    check "owner_lib writes this program's Executable Protocol " &
      "Note, listing test/1, complete-request/1, but contrib_lib's answer " &
      "already wrote it at " in o
    check "fail_contrib_first.nim(6, 8), listing complete-request/1" in o
    check "import owner_lib (or a module that imports it) before " in o
    check "so that owner_lib writes the note when every id is known" in o

  test "an id added after the note was written, without an owner":
    let o = compileFails("fail_late_add")
    check "contrib_lib's answer adds the protocol help-json/1 to this " &
      "program's Executable Protocol Note, but contrib_lib's answer " &
      "already wrote the note at " in o
    check "add every id before " in o

  test "an id added after the owner wrote the note":
    let o = compileFails("fail_add_after_owner")
    check "adds the protocol help-json/1" in o
    check "but owner_lib already wrote the note at " in o
    check "add every id before " in o

  test "two owners":
    check "other_owner and owner_lib both write this program's " &
      "Executable Protocol Note" in compileFails("fail_two_owners")

  test "the note written twice by one writer":
    check "owner_lib writes this program's Executable Protocol " &
      "Note a second time" in compileFails("fail_written_twice")

  test "a library that is not the owner writes a note":
    check "contrib_lib's writeAnyway writes this program's Executable " &
      "Protocol Note, but owner_lib claimed it; add the ids with " &
      "addProgramProtocol" in compileFails("fail_not_owner")

  test "the owner imported after a library that answers at start-up":
    let o = compileFails("fail_startup_first")
    check "owner_lib (owner_lib) answers this program's protocols, but " &
      "startup_lib was imported before owner_lib: it already wrote the " &
      "program's Executable Protocol Note at " in o
    check "startup_lib.nim(25, 18), listing test/1, and answers test/1 " &
      "itself when the program starts, so the program would have two " &
      "answerers; import owner_lib (or a module that imports it) before " &
      "startup_lib (or before the first module that imports it)" in o

  test "the same, with the library's copy of the registry":
    let dir = buildDir("registry-vendored-startup-src")
    vendoredCopy(dir)
    let r = compileNimFails(dir / "vendored_startup_program.nim",
      "registry-vendored-startup")
    checkpoint r.output
    check r.code != 0
    check not r.timedOut
    check "owner_lib (owner_lib) answers this program's protocols, but " &
      "vendored_startup was imported before owner_lib" in r.output

  test "a malformed id":
    check "contrib_lib's answer: 'Test/1' is not a protocol id" in
      compileFails("fail_bad_id")

suite "negative controls":

  test "copies with other cache keys do not share the registry: two notes":
    let dir = buildDir("registry-vendored-other-keys-src")
    vendoredCopy(dir, keySuffix = "-other")
    let p = readExecProtocols(compileNim(dir / "vendored_program.nim",
      "vendored_program_other_keys"))
    check p.documents.len == 2
    check p.ids == @[completeRequestProtocol, testProtocol]

  test "a start-up library that does not say so: the owner takes the note":
    check oneNote(compileNim(fixtures / "fail_startup_first.nim",
      "startup_first_unmarked",
      flags = ["-d:startupLibAnswersAtStartup=false"])) == @[testProtocol]

  test "copies with other cache keys: no refusal, and two notes":
    let dir = buildDir("registry-vendored-startup-other-keys-src")
    vendoredCopy(dir, keySuffix = "-other")
    let p = readExecProtocols(compileNim(dir / "vendored_startup_program.nim",
      "vendored_startup_program_other_keys"))
    check p.documents.len == 2
    check p.ids == @[testProtocol]

  test "the fixture libraries write nothing unless they are used":
    check readExecProtocols(compileNim(fixtures / "owner_lib.nim",
      "owner_lib_alone")).documents.len == 0
