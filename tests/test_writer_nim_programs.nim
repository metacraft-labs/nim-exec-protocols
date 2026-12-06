## test_writer_nim_programs: Nim programs that embed their note, built with
## the compiler that runs this test for this host (C, C++ and JavaScript
## backends), then read, stripped, cut down and read again.
##
## The fixtures are in ``tests/fixtures/``. The images are real builds for
## the host: ELF on Linux, Mach-O on macOS. On Linux the checks also read
## them with binutils' ``readelf`` and change them with binutils' ``strip``
## and ``objcopy``; on every host with ``llvm-strip`` and ``llvm-objcopy``.
## They are read with this library's reader. Nothing is mocked, and nothing
## built here is run.
##
## A Nim module that only writes a note is also generated for foreign
## targets (Windows, macOS, big-endian Linux, WebAssembly) and its C file
## compiled and linked with the cross toolchain, so the code the writer
## emits through the Nim compiler is shown to place the record in every
## format, not only the host's.
##
## Negative controls: a program without a note declares nothing; a program
## built on the reader holds the magic and is not read as a note; neither
## is this test's own binary.

import std/[json, os, strutils, unittest]
import exec_protocols
import ./harness

const fixtures = testsDir / "fixtures"

proc readelf(args: varargs[string]): string =
  mustRun(hostTool("readelf"), @args)

const
  hostFormat = when defined(macosx): ifMachO else: ifElf
  hostSection = when defined(macosx): nsMachOSection else: nsElfSection

suite "a host program with the C backend":

  let image = compileNim(fixtures / "two_modules.nim", "two_modules")
  let all = @[completeRequestProtocol, helpJsonProtocol, testProtocol]

  test "two modules' notes are merged, a repeated id counted once":
    let p = readExecProtocols(image)
    check p.format == hostFormat
    check p.ids == all
    check p.sources == @[hostSection, hostSection]
    check p.diagnostics.len == 0
    check not p.foundByScan

  test "strip keeps the note":
    var strippers = @[(llvm("llvm-strip"), "--strip-all", "llvm-all")]
    when defined(linux):
      strippers.add((hostTool("strip"), "--strip-debug", "debug"))
      strippers.add((hostTool("strip"), "--strip-all", "all"))
    for (tool, flag, name) in strippers:
      let stripped = buildDir("two_modules-strip-" & name) / "image"
      discard mustRun(tool, [flag, "-o", stripped, image])
      let p = readExecProtocols(stripped)
      checkpoint tool & " " & flag
      check p.ids == all
      check p.sources == @[hostSection, hostSection]

  when defined(linux):
    test "readelf -n lists the records; the section and segment are as specified":
      let notes = readelf("-n", "-W", image)
      check notes.count(noteOwner) == 2
      check elfSectionName in notes
      # The section: SHT_NOTE, flag A only, alignment 4.
      var sectionLine = ""
      for line in readelf("-S", "-W", image).splitLines():
        if (elfSectionName & " ") in line:
          sectionLine = line
      checkpoint sectionLine
      let fields = sectionLine.split(']')[^1].splitWhitespace()
      # name type address offset size entsize flags link info align
      check fields[0] == elfSectionName
      check fields[1] == "NOTE"
      check fields[6] == "A"
      check fields[^1] == "4"
      # The section is in a PT_NOTE segment: find the NOTE program headers'
      # indexes, then the section-to-segment line of one of them.
      let segments = readelf("-l", "-W", image)
      var noteIndexes: seq[string] = @[]
      var n = 0
      var inHeaders = false
      for line in segments.splitLines():
        if line.strip.startsWith("Type "):
          inHeaders = true
          continue
        if inHeaders and line.strip.len == 0:
          inHeaders = false
        if inHeaders and line.strip.len > 0 and not line.strip.startsWith("["):
          if line.strip.startsWith("NOTE "):
            noteIndexes.add(align($n, 2, '0'))
          inc n
      check noteIndexes.len > 0
      var mapped = false
      for line in segments.splitLines():
        let s = line.strip
        for idx in noteIndexes:
          if s.startsWith(idx & " ") and elfSectionName in s:
            mapped = true
      check mapped

    test "without section headers the PT_NOTE segment is read":
      let bare = buildDir("two_modules-nosections") / "image"
      discard mustRun(llvm("llvm-objcopy"), ["--strip-sections", image, bare])
      check not readelf("-S", "-W", bare).contains(elfSectionName)
      let p = readExecProtocols(bare)
      check p.ids == all
      check p.sources == @[nsElfSegment, nsElfSegment]
      check p.diagnostics.len == 0

    test "a removed section leaves no note, and the document is nowhere else":
      let removed = buildDir("two_modules-removed") / "image"
      discard mustRun(hostTool("objcopy"), ["--remove-section",
        elfSectionName, image, removed])
      let p = readExecProtocols(removed)
      check p.ids.len == 0
      check p.documents.len == 0
      check p.diagnostics.len == 0

suite "other backends and forms":

  test "C++ backend":
    let image = compileNim(fixtures / "two_modules.nim", "two_modules_cpp",
      backend = "cpp")
    let p = readExecProtocols(image)
    check p.ids == @[completeRequestProtocol, helpJsonProtocol, testProtocol]
    check p.sources == @[hostSection, hostSection]

  test "JavaScript backend: a text image the scan reads":
    let script = compileNim(fixtures / "two_modules.nim", "two_modules_js",
      backend = "js")
    let text = readFile(script)
    # The documents are in the file with real LF bytes.
    check formatDocument([testProtocol, completeRequestProtocol]) in text
    check formatDocument([helpJsonProtocol, testProtocol]) in text
    let p = readExecProtocols(script)
    check p.format == ifUnknown
    check p.ids == @[completeRequestProtocol, helpJsonProtocol, testProtocol]
    check p.sources == @[nsScan, nsScan]
    check p.foundByScan
    check p.diagnostics.len == 0

  test "a macro that computes the ids":
    let p = readExecProtocols(compileNim(fixtures / "macro_user.nim",
      "macro_user"))
    check p.ids == @[configSchemaProtocol, testProtocol]
    check p.sources == @[hostSection]

  test "a note that lists no protocol":
    let p = readExecProtocols(compileNim(fixtures / "no_ids.nim", "no_ids"))
    check p.ids.len == 0
    check p.sources == @[hostSection]
    check p.diagnostics.len == 0

  test "a malformed id stops the compile":
    let r = compileNimFails(fixtures / "bad_id.nim", "bad_id")
    check r.code != 0
    check "embedExecProtocols: not a protocol id: 'Test/1'" in r.output

suite "a Nim module's note compiled for foreign targets":

  # ``emit_only`` writes a note and holds nothing else, so the C file the Nim
  # compiler generates for it needs no other module: it is generated for the
  # foreign target (``--compileOnly --os:... --cpu:...``) and compiled with
  # the cross toolchain against the compiler's ``nimbase.h``, which needs only
  # freestanding headers. The image is then linked from it alone.

  proc nimModuleC(name, os, cpu: string): tuple[file: string; flags: seq[string]] =
    ## The C file Nim generates for ``emit_only`` for ``os``/``cpu``, and
    ## the include flags its compile command names.
    let dir = buildDir(name)
    discard mustRun(getCurrentCompilerExe(), ["c", "--compileOnly",
      "--hints:off", "--warnings:off", "--skipParentCfg", "--skipUserCfg",
      "--path:" & srcDir, "--os:" & os, "--cpu:" & cpu,
      "--nimcache:" & (dir / "nimcache"), fixtures / "emit_only_main.nim"])
    let commands = parseFile(dir / "nimcache" / "emit_only_main.json")
    for c in commands["compile"]:
      let file = c[0].getStr
      if "nimExecProtocolsNote" in readFile(file):
        result.file = file
        for word in c[1].getStr.splitWhitespace():
          if word.startsWith("-I"):
            result.flags.add(word)
    doAssert result.file.len > 0, "no generated C file holds the note"

  let expected = @[helpJsonProtocol, testProtocol]

  test "Windows x86_64 (MSVC and MinGW conventions) and i386 (MSVC)":
    for (target, cpu) in [("x86_64-pc-windows-msvc", "amd64"),
                          ("x86_64-pc-windows-gnu", "amd64"),
                          ("i686-pc-windows-msvc", "i386")]:
      let c = nimModuleC("nim-pe-" & target, "windows", cpu)
      let p = readExecProtocols(buildPe("nim-pe-image-" & target, target, [],
        [c.file], c.flags))
      checkpoint target
      check p.format == ifPe
      check p.ids == expected
      check p.sources == @[nsPeSection]

  test "macOS arm64":
    let c = nimModuleC("nim-macho", "macosx", "arm64")
    let p = readExecProtocols(buildMachO("nim-macho-image", "arm64", [],
      [c.file], c.flags))
    check p.format == ifMachO
    check p.ids == expected
    check p.sources == @[nsMachOSection]

  test "Linux powerpc64 (big-endian) and i386":
    for (target, cpu) in [("powerpc64-linux-gnu", "powerpc64"),
                          ("i386-linux-gnu", "i386")]:
      let c = nimModuleC("nim-elf-" & cpu, "linux", cpu)
      let p = readExecProtocols(buildElf("nim-elf-image-" & cpu, target, [],
        [c.file], c.flags))
      checkpoint target
      check p.format == ifElf
      check p.ids == expected
      check p.sources == @[nsElfSection]

  test "WebAssembly":
    let c = nimModuleC("nim-wasm", "linux", "wasm32")
    let p = readExecProtocols(buildWasm("nim-wasm-image", [], [c.file],
      c.flags))
    check p.format == ifWasm
    check p.ids == expected
    check p.sources == @[nsWasmSection]

suite "negative controls":

  test "a program without a note declares nothing":
    let p = readExecProtocols(compileNim(fixtures / "plain.nim", "plain"))
    check p.format == hostFormat
    check p.ids.len == 0
    check p.documents.len == 0

  test "a program built on the reader holds the magic and is not a note":
    let image = compileNim(fixtures / "reader_program.nim", "reader_program")
    check magicText() in readFile(image)      # the control is meaningful
    let p = readExecProtocols(image)
    check p.ids.len == 0
    check p.documents.len == 0
    check p.diagnostics.len == 0

  test "this test's own binary is not a note either":
    let me = getAppFilename()
    check magicText() in readFile(me)
    let p = readExecProtocols(me)
    check p.ids.len == 0
    check p.documents.len == 0
