## test_registry: the program's one note, shared by the libraries that
## answer protocols on its first argument (``exec_protocols/registry``).
##
## The registry works at compile time, so most cases are programs: the
## fixtures in ``tests/fixtures/registry/`` are an owner (``owner_lib``,
## which claims the note when imported and writes it later, as an
## entry-point library does), a library that answers a protocol itself
## (``contrib_lib``, which writes the note when no owner claimed it, as a
## command-line library does), and programs that use them in each order.
## The entry points have fixtures of their own: ``entries_lib`` declares
## entries as an entry-point library does (combinable, or, for an entry
## that replaces the program's ``main``, not), ``cmdline_lib`` the
## program's own command line as ``main``, and ``sole_lib`` a test
## framework's ``tests`` entry that cannot be combined, declared by every
## suite; programs combine them in every order.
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
## comes from the shared keys; the same holds for the entry points, whose
## refusal across two copies goes away when their keys differ.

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

proc registerEntries(): seq[ProgramEntry] {.compileTime.} =
  addProgramEntry("main", "the test", combinable = true)
  addProgramEntry("complete", "the test", combinable = true)
  addProgramEntry("main", "another library", combinable = true)
  addProgramEntry("complete", "the test", combinable = true)
  programEntries()

const entriesRegistered = registerEntries()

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

  test "entry points: in the order declared, a combinable name once":
    check entriesRegistered == @[
      (name: "main", by: "the test", place: "(unknown position)",
        combinable: true),
      (name: "complete", by: "the test", place: "(unknown position)",
        combinable: true)]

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

  test "a malformed id":
    check "contrib_lib's answer: 'Test/1' is not a protocol id" in
      compileFails("fail_bad_id")

suite "entry points that can share the program":

  test "two names, and main declared by two libraries, compile":
    let image = compileNim(fixtures / "entries_combinable.nim",
      "entries_combinable")
    check mustRun(image, []) ==
      "main combinable cmdline_lib's ownCommandLine (cmdline_lib)\n" &
      "complete combinable entries_lib's entry (entries_lib)\n\n"

  test "an entry that cannot be combined, alone and declared twice":
    let image = compileNim(fixtures / "entries_sole_alone.nim",
      "entries_sole_alone")
    check mustRun(image, []) ==
      "tests alone sole_lib's soleSuite (sole_lib)\n\n"
    check oneNote(image) == @[testProtocol]

  test "declared from templates and generics, beside a when branch":
    let image = compileNim(fixtures / "entries_sole_instantiated.nim",
      "entries_sole_instantiated")
    check mustRun(image, []) ==
      "tests alone sole_lib's soleSuite (sole_lib)\n\n"

  test "the note written from a procedure's body (C and C++)":
    # The first statement that writes the note expands in a procedure: its
    # record is placed at the C file's scope, where it compiles, and is in
    # the binary.
    for backend in ["c", "cpp"]:
      checkpoint backend
      let image = compileNim(fixtures / "sole_in_routine.nim",
        "sole_in_routine_" & backend, backend = backend)
      check mustRun(image, []) ==
        "tests alone sole_lib's soleSuite (sole_lib)\n\n"
      check oneNote(image) == @[testProtocol]

  test "a procedure never called carries no record":
    # The limit of the above: the record is part of the procedure's code,
    # which is generated only when the program calls it.
    let image = compileNim(fixtures / "sole_in_routine.nim",
      "sole_in_routine_never", flags = ["-d:neverCalled"])
    check mustRun(image, []) ==
      "tests alone sole_lib's soleSuite (sole_lib)\n\n"
    let p = readExecProtocols(image)
    check p.documents.len == 0
    check p.ids.len == 0

suite "an entry that cannot be combined stops the compile":
  # Each message names the entry being declared and its library and place,
  # then the entry already declared and its library and place, then the
  # entry that needs an executable of its own.

  test "declared first, then a combinable entry":
    let o = compileFails("fail_sole_then_entry")
    check "entries_lib's entry (entries_lib) declares the entry point " &
      "'main' at " in o
    check "fail_sole_then_entry.nim(9, 7), but sole_lib's soleSuite " &
      "(sole_lib) already declared the entry point 'tests' at " in o
    check "fail_sole_then_entry.nim(7, 11): 'tests' (sole_lib's soleSuite " &
      "(sole_lib)) cannot be combined with any other entry point in one " &
      "executable; give it an executable of its own, one that does not " &
      "also have the entry point 'main' declared by entries_lib's entry " &
      "(entries_lib)" in o

  test "declared second, after a combinable entry":
    let o = compileFails("fail_entry_then_sole")
    check "sole_lib's soleSuite (sole_lib) declares the entry point " &
      "'tests' at " in o
    check "fail_entry_then_sole.nim(8, 11), but entries_lib's entry " &
      "(entries_lib) already declared the entry point 'main' at " in o
    check "fail_entry_then_sole.nim(7, 7): 'tests' (sole_lib's soleSuite " &
      "(sole_lib)) cannot be combined with any other entry point in one " &
      "executable; give it an executable of its own, one that does not " &
      "also have the entry point 'main' declared by entries_lib's entry " &
      "(entries_lib)" in o

  test "the command line, then a module that declares it":
    let o = compileFails("fail_cmdline_then_sole_module")
    check "sole_lib's soleSuite (sole_lib) declares the entry point " &
      "'tests' at " in o
    check "sole_module.nim(6, 11), but cmdline_lib's ownCommandLine " &
      "(cmdline_lib) already declared the entry point 'main' at " in o
    check "fail_cmdline_then_sole_module.nim(6, 16): 'tests'" in o

  test "a module that declares it, then the command line":
    let o = compileFails("fail_sole_module_then_cmdline")
    check "cmdline_lib's ownCommandLine (cmdline_lib) declares the entry " &
      "point 'main' at " in o
    check "fail_sole_module_then_cmdline.nim(7, 16), but sole_lib's " &
      "soleSuite (sole_lib) already declared the entry point 'tests' at " in o
    check "sole_module.nim(6, 11): 'tests' (sole_lib's soleSuite " &
      "(sole_lib)) cannot be combined" in o
    check "the entry point 'main' declared by cmdline_lib's " &
      "ownCommandLine (cmdline_lib)" in o

  test "two entries that cannot be combined":
    let o = compileFails("fail_two_sole")
    check "entries_lib's soleEntry (entries_lib) declares the entry point " &
      "'fuzz-parse' at " in o
    check "but sole_lib's soleSuite (sole_lib) already declared the entry " &
      "point 'tests' at " in o
    check "neither can be combined with another entry point in one " &
      "executable; give each an executable of its own" in o

  test "the same name, not combinable, declared by two libraries":
    let o = compileFails("fail_sole_same_name")
    check "entries_lib's soleEntry (entries_lib) declares the entry point " &
      "'tests' at " in o
    check "but sole_lib's soleSuite (sole_lib) already declared the entry " &
      "point 'tests' at " in o
    check "neither can be combined" in o

  test "the same name, not combinable, then combinable":
    let o = compileFails("fail_sole_then_combinable_same_name")
    check "entries_lib's entry (entries_lib) declares the entry point " &
      "'tests' at " in o
    check "but sole_lib's soleSuite (sole_lib) already declared the entry " &
      "point 'tests' at " in o
    check "'tests' (sole_lib's soleSuite (sole_lib)) cannot be combined " &
      "with any other entry point in one executable; give it an " &
      "executable of its own, one that does not also have the entry " &
      "point 'tests' declared by entries_lib's entry (entries_lib)" in o

  test "the same name, combinable, then not combinable":
    let o = compileFails("fail_combinable_then_sole_same_name")
    check "sole_lib's soleSuite (sole_lib) declares the entry point " &
      "'tests' at " in o
    check "but entries_lib's entry (entries_lib) already declared the " &
      "entry point 'tests' at " in o
    check "'tests' (sole_lib's soleSuite (sole_lib)) cannot be combined" in o

  test "across two copies of the registry":
    let dir = buildDir("registry-vendored-sole-src")
    vendoredCopy(dir)
    let r = compileNimFails(dir / "vendored_sole_program.nim",
      "registry-vendored-sole")
    checkpoint r.output
    check r.code != 0
    check not r.timedOut
    check "vendored_sole's vendoredSoleSuite (vendored_sole) declares the " &
      "entry point 'tests' at " in r.output
    check "but entries_lib's entry (entries_lib) already declared the " &
      "entry point 'main' at " in r.output

  test "across two copies of the registry, the copy's entry first":
    let dir = buildDir("registry-vendored-sole-first-src")
    vendoredCopy(dir)
    let r = compileNimFails(dir / "vendored_sole_first_program.nim",
      "registry-vendored-sole-first")
    checkpoint r.output
    check r.code != 0
    check not r.timedOut
    check "entries_lib's entry (entries_lib) declares the entry point " &
      "'main' at " in r.output
    check "but vendored_sole's vendoredSoleSuite (vendored_sole) already " &
      "declared the entry point 'tests' at " in r.output
    check "'tests' (vendored_sole's vendoredSoleSuite (vendored_sole)) " &
      "cannot be combined" in r.output

  test "a malformed entry name":
    check "entries_lib's entry (entries_lib): 'Main' is not an entry " &
      "point name" in compileFails("fail_bad_entry_name")

suite "negative controls":

  test "copies with other cache keys do not share the entry points":
    let dir = buildDir("registry-vendored-sole-other-keys-src")
    vendoredCopy(dir, keySuffix = "-other")
    discard compileNim(dir / "vendored_sole_program.nim",
      "vendored_sole_program_other_keys")

  test "copies with other cache keys do not share the registry: two notes":
    let dir = buildDir("registry-vendored-other-keys-src")
    vendoredCopy(dir, keySuffix = "-other")
    let p = readExecProtocols(compileNim(dir / "vendored_program.nim",
      "vendored_program_other_keys"))
    check p.documents.len == 2
    check p.ids == @[completeRequestProtocol, testProtocol]

  test "the fixture libraries write nothing unless they are used":
    check readExecProtocols(compileNim(fixtures / "owner_lib.nim",
      "owner_lib_alone")).documents.len == 0
