## test_reader_scan: the scan that reads text images (a JavaScript file, or
## any image whose toolchain could not place a section), and images the
## reader does not recognise.
##
## A text image is text, so the images here are written as files by the
## test: no object format is imitated, and nothing is mocked. The scan's
## behaviour on real compiled images (a JavaScript build, a record of
## another owner, a reader's own binary) is covered by
## ``test_writer_nim_programs`` and ``test_reader_foreign_images``.

import std/[os, strutils, times, unittest]
import exec_protocols
import ./harness

proc textImage(name, text: string): string =
  result = buildDir("scan-" & name) / "image.js"
  writeFile(result, text)

suite "the scan of a text image":

  test "a document is read up to its empty line, not past it":
    let text = "var note = `" & docText("1", testProtocol,
      completeRequestProtocol) & helpJsonProtocol & "\n`;\n"
    let p = readExecProtocols(textImage("ended", text))
    check p.format == ifUnknown
    check p.ids == @[completeRequestProtocol, testProtocol]
    check helpJsonProtocol notin p.ids
    check p.sources == @[nsScan]
    check p.documents[0].offset == int64(text.find(magicText()))
    check p.diagnostics.len == 0

  test "several documents are merged, a repeated id counted once":
    let text = "a = `" & docText("1", testProtocol) & "`;\nb = `" &
      docText("1", testProtocol, configSchemaProtocol) & "`;\n"
    let p = readExecProtocols(textImage("two", text))
    check p.ids == @[configSchemaProtocol, testProtocol]
    check p.sources == @[nsScan, nsScan]

  test "an occurrence that is not a document is skipped without a report":
    let text = magicText() & "\0 a C string\n" & magicText() & "1 trailing\n\n" &
      "then `" & docText("1", helpJsonProtocol) & "`"
    let p = readExecProtocols(textImage("skip", text))
    check p.ids == @[helpJsonProtocol]
    check p.sources == @[nsScan]
    check p.diagnostics.len == 0

  test "an unknown major is ignored and reported":
    let text = "x = `" & docText("2", testProtocol) & "`; y = `" &
      docText("1", helpJsonProtocol) & "`"
    let p = readExecProtocols(textImage("major", text))
    check p.ids == @[helpJsonProtocol]
    check p.kinds == @[dkUnknownMajor]
    check p.diagnosticLines[0].contains("offset 0x5: unknown-major")

  test "a diagnostic names its offset in hexadecimal, the most significant " &
      "digit first":
    for (at, hex) in [(0x12, "0x12"), (0x1a3, "0x1a3"), (0x10000, "0x10000")]:
      let text = repeat('.', at) & docText("2", testProtocol)
      let p = readExecProtocolsFrom(text, "far")
      checkpoint hex
      check p.kinds == @[dkUnknownMajor]
      check p.diagnostics[0].offset == int64(at)
      check p.diagnosticLines[0].startsWith("far: offset " & hex &
        ": unknown-major")

  test "a malformed id line is ignored and reported, an unknown id silently":
    let text = docText("1", "Not/1", "future-thing/1", testProtocol)
    let p = readExecProtocols(textImage("idlines", text))
    check p.ids == @[testProtocol]
    check p.kinds == @[dkBadIdLine]
    check "Not/1" in p.diagnosticLines[0]
    check "future-thing" notin p.diagnosticLines[0]

  test "the scan can be switched off":
    let text = docText("1", testProtocol)
    let p = readExecProtocols(textImage("off", text), withoutScan())
    check p.ids.len == 0
    check p.documents.len == 0

  test "a document over the size limit is not one":
    var lines: seq[string] = @[]
    for i in 0 .. maxDocumentBytes div 8:
      lines.add("p" & $i & "/1")
    let text = docText("1", lines) & docText("1", testProtocol)
    let p = readExecProtocols(textImage("long", text))
    check p.ids == @[testProtocol]

  test "a document of exactly the size limit is one":
    let ids = idsFilling(maxDocumentBytes)
    let doc = docText("1", ids)
    check doc.len == maxDocumentBytes
    let p = readExecProtocolsFrom("x = `" & doc & "`;\n", "limit",
      ReadOptions(acceptUnknownIds: true))
    check p.sources == @[nsScan]
    check p.documents[0].ids == ids
    check p.diagnostics.len == 0

  test "many magics without an empty line are read in linear time":
    # Quadratic work here (each occurrence searching 64 KiB for its end)
    # would take minutes; the bound is loose on purpose.
    let text = repeat(magicText(), 500_000) & docText("1", testProtocol)
    let started = epochTime()
    let p = readExecProtocolsFrom(text, "many")
    check epochTime() - started < 20.0
    check p.ids == @[testProtocol]

  test "many malformed documents sharing one empty line are read in linear time":
    # Each occurrence has a header and ends at the same empty line, 50 KiB
    # on. Parsing each one to its end costs 50 KiB per occurrence: 8 s for
    # the first text and 30 s for the second in a debug build, against
    # 0.5 s read linearly. In the first text a control byte follows each
    # header: a malformed occurrence costs only its prefix up to the bad
    # byte. In the second the one control byte is at the end: the
    # occurrences before it are skipped unparsed once the first is parsed.
    let header = docText("1")[0 .. ^2]
    let afterEach = repeat(header & "\x01", 2800) & "\n\n"
    let atTheEnd = repeat(header, 2800) & "\x01\n\n"
    for (name, window) in [("after each header", afterEach),
                           ("at the end", atTheEnd)]:
      let text = repeat(window, 300) & docText("1", testProtocol)
      let started = epochTime()
      let p = readExecProtocolsFrom(text, "many-malformed")
      checkpoint name & ": " & $(epochTime() - started) & " s"
      check epochTime() - started < 3.0
      check p.ids == @[testProtocol]
      check p.documents.len == 1
      check p.diagnostics.len == 0

suite "images the reader does not recognise":

  test "bytes without a document declare nothing":
    let p = readExecProtocols(textImage("none", "just some text\n\n"))
    check p.format == ifUnknown
    check p.ids.len == 0
    check p.documents.len == 0
    check p.diagnostics.len == 0

  test "an empty file declares nothing":
    let p = readExecProtocols(textImage("empty", ""))
    check p.ids.len == 0

  test "a missing file raises":
    expect IOError:
      discard readExecProtocols(buildDir("scan-missing") / "absent")

  test "a Java class file is not taken for a universal Mach-O file":
    # Class files share the fat magic; the next word, read as the slice
    # count, is their version: minor 0 and major 45 (Java 1.1), 52 (Java
    # 8), 65 (Java 21), or a preview minor 0xffff with any major.
    for version in ["\x00\x00\x00\x2d", "\x00\x00\x00\x34",
                    "\x00\x00\x00\x41", "\xff\xff\x00\x41"]:
      let cls = "\xca\xfe\xba\xbe" & version & repeat('\0', 4096)
      let p = readExecProtocolsFrom(cls, "Example.class")
      checkpoint version.toHex
      check p.format == ifUnknown
      check p.slices.len == 0
      check p.diagnostics.len == 0
