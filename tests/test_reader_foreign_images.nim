## test_reader_foreign_images: images of every object format, built for
## other machines than the one that runs the test, read here.
##
## Each image is compiled and linked by real tools: clang for the target,
## then ld.lld (ELF), ld64.lld (Mach-O), lld-link (PE) or wasm-ld
## (WebAssembly), and llvm-lipo for universal Mach-O files. The C unit that
## carries a note is exactly what the writer emits (``noteCSource``), so
## these images show that the writer's code places the record where each
## format's reader looks, for targets this host cannot run. Records of any
## content, malformed ones included, go into real images through
## ``rawUnit``, which puts given bytes in the note section.
##
## One image is constructed byte by byte instead: a big-endian (PowerPC)
## Mach-O file. No current toolchain produces one (LLVM's Mach-O writer
## dropped 32-bit PowerPC, and lld links no PowerPC Mach-O), and the
## reader's big-endian Mach-O path would otherwise go untested. Its layout
## follows <mach-o/loader.h>: a ``mach_header``, one ``LC_SEGMENT`` with one
## ``section``, and the section's bytes.
##
## A second constructed image is hostile on purpose: an ELF header and a
## thousand section headers that all name one note region. No toolchain
## writes such a file; it shows that the reader walks note bytes a bounded
## number of times however many headers point at them.
##
## Negative controls: per mechanism (ELF sections, ELF segments, Mach-O thin
## and universal, PE, WebAssembly) an image whose record has another owner
## is not read as a note. A record's descriptor is the document's own bytes,
## so the scan skips the descriptor of every well-formed record the reader
## walked, whatever its owner; the controls check that the image then
## declares nothing at all, with the scan on. They are paired with an image
## that carries the same foreign record and a document as plain data
## (``textUnit``), which the scan does find: the skip covers the
## descriptors, not the image.
##
## The scan runs only when the image has no record of an accepted owner:
## one malformed record of the accepted owner, of any kind, keeps a valid
## document carried as data from being read.

import std/[os, strutils, unittest]
import exec_protocols
import ./harness

proc otherOwnerUnit(format: ObjectFormat; ids: openArray[string];
                    bigEndian = false): string =
  ## A record of the owner ``OTHERPROT`` (as long as ``EXECPROTO``), type 1,
  ## carrying a valid document.
  rawUnit(format, formatRecord(formatDocument(ids), bigEndian,
    owner = "OTHERPROT"))

proc textUnit(text: string): string =
  ## A C unit that carries ``text`` as data, outside any note section: a
  ## string constant the linker keeps (``used``), as a program whose
  ## toolchain cannot place a section carries its document.
  var lit = ""
  for c in text:
    case c
    of '\n': lit.add("\\n")
    of '"', '\\': lit.add('\\'); lit.add(c)
    else: lit.add(c)
  "__attribute__((used)) const char testText" & $text.len & "[] = \"" & lit &
    "\";\n"

proc buildFor(format: ObjectFormat; name: string;
              units: openArray[string]): string =
  ## An image of ``format`` for a machine other than this host's.
  case format
  of ofElf: buildElf(name, "x86_64-linux-gnu", units)
  of ofMachO: buildMachO(name, "arm64", units)
  of ofPe: buildPe(name, "x86_64-pc-windows-msvc", units)
  of ofWasm: buildWasm(name, units)

proc stripSections(image, name: string): string =
  ## A copy of ``image`` without section headers (llvm-objcopy
  ## --strip-sections), which leaves the program headers and so the
  ## ``PT_NOTE`` segment.
  result = buildDir(name) / "image.nosections"
  discard mustRun(llvm("llvm-objcopy"), ["--strip-sections", image, result])

proc fileHas(path, text: string): bool =
  readFile(path).contains(text)

const elfTargets = [
  ("x86_64-linux-gnu", "64-bit little-endian"),
  ("i386-linux-gnu", "32-bit little-endian"),
  ("powerpc64-linux-gnu", "64-bit big-endian"),
  ("powerpc-linux-gnu", "32-bit big-endian"),
  ("aarch64-linux-gnu", "64-bit little-endian, another machine")]

suite "ELF images for other machines":

  for (target, what) in elfTargets:
    test "ELF " & what & " (" & target & "): two notes merged":
      let image = buildElf("elf-" & target, target, [
        noteUnit([testProtocol, completeRequestProtocol]),
        noteUnit([helpJsonProtocol, testProtocol])])
      let p = readExecProtocols(image)
      check p.format == ifElf
      check p.ids == @[completeRequestProtocol, helpJsonProtocol, testProtocol]
      check p.sources == @[nsElfSection, nsElfSection]
      check p.diagnostics.len == 0
      check not p.foundByScan

      # Without section headers the PT_NOTE segment is read.
      let bare = stripSections(image, "elf-nosh-" & target)
      let q = readExecProtocols(bare)
      check q.ids == p.ids
      check q.sources == @[nsElfSegment, nsElfSegment]
      check q.diagnostics.len == 0

    test "ELF " & what & " (" & target & "): another owner is not a note":
      let big = target.startsWith("powerpc")
      let image = buildElf("elf-other-" & target, target,
        [otherOwnerUnit(ofElf, [testProtocol], big)])
      check readExecProtocols(image, withoutScan()).ids.len == 0
      # Nor found by the scan: its descriptor is skipped.
      let p = readExecProtocols(image)
      check p.documents.len == 0
      check p.ids.len == 0
      check p.diagnostics.len == 0
      let bare = stripSections(image, "elf-other-nosh-" & target)
      let q = readExecProtocols(bare)
      check q.documents.len == 0
      check q.diagnostics.len == 0

suite "Mach-O images":

  test "thin x86_64 and arm64, and a universal file read per slice":
    let x86 = buildMachO("macho-x86_64", "x86_64", [
      noteUnit([testProtocol]), noteUnit([completeRequestProtocol])])
    let arm = buildMachO("macho-arm64", "arm64", [
      noteUnit([testProtocol, helpJsonProtocol])])
    let px = readExecProtocols(x86)
    check px.format == ifMachO
    check px.ids == @[completeRequestProtocol, testProtocol]
    check px.sources == @[nsMachOSection, nsMachOSection]
    check px.diagnostics.len == 0
    let pa = readExecProtocols(arm)
    check pa.ids == @[helpJsonProtocol, testProtocol]
    check pa.sources == @[nsMachOSection]

    let fat = buildUniversal("macho-universal", [x86, arm])
    let pf = readExecProtocols(fat)
    check pf.format == ifMachOUniversal
    check pf.diagnostics.len == 0
    check pf.slices.len == 2
    check pf.slices[0].cpuType == 0x01000007'u32       # CPU_TYPE_X86_64
    check pf.slices[0].ids == px.ids
    check pf.slices[1].cpuType == 0x0100000C'u32       # CPU_TYPE_ARM64
    check pf.slices[1].ids == pa.ids
    check pf.ids == @[completeRequestProtocol, helpJsonProtocol, testProtocol]
    for d in pf.documents:
      check d.source == nsMachOSection
      check d.slice in [0, 1]
      check d.offset >= pf.slices[d.slice].offset
    # ``-dead_strip`` was on: the record survived it because it is used.

  test "another owner is not a note, thin or universal":
    let image = buildMachO("macho-other", "arm64",
      [otherOwnerUnit(ofMachO, [testProtocol])])
    check readExecProtocols(image, withoutScan()).ids.len == 0
    check readExecProtocols(image).documents.len == 0
    let x86 = buildMachO("macho-other-x86_64", "x86_64",
      [otherOwnerUnit(ofMachO, [helpJsonProtocol])])
    let fat = buildUniversal("macho-other-universal", [x86, image])
    let p = readExecProtocols(fat)
    check p.format == ifMachOUniversal
    check p.slices.len == 2
    check p.documents.len == 0
    check p.diagnostics.len == 0

  test "a big-endian Mach-O file (constructed; see the header)":
    proc be32(v: int): string =
      result = newString(4)
      for i in 0 .. 3:
        result[i] = char((v shr (8 * (3 - i))) and 0xFF)
    proc name16(s: string): string = s & repeat('\0', 16 - s.len)
    let rec = formatRecord(formatDocument([testProtocol]), bigEndian = true)
    let header = 28
    let segCmd = 56 + 68
    let dataAt = header + segCmd
    var image = be32(0xFEEDFACE) & be32(18) & be32(0) & be32(2) & be32(1) &
      be32(segCmd) & be32(0)                       # mach_header, CPU_TYPE_POWERPC
    image.add(be32(1) & be32(segCmd) & name16("__TEXT") & be32(0) &
      be32(rec.len) & be32(dataAt) & be32(rec.len) & be32(5) & be32(5) &
      be32(1) & be32(0))                           # segment_command
    image.add(name16("__xproto") & name16("__TEXT") & be32(0) & be32(rec.len) &
      be32(dataAt) & be32(2) & be32(0) & be32(0) & be32(0) & be32(0) &
      be32(0))                                     # section
    check image.len == dataAt
    image.add(rec)
    let p = readExecProtocolsFrom(image, "ppc.macho")
    check p.format == ifMachO
    check p.ids == @[testProtocol]
    check p.sources == @[nsMachOSection]
    check p.diagnostics.len == 0

suite "PE images":

  for target in ["x86_64-pc-windows-msvc", "i686-pc-windows-msvc",
                 "aarch64-pc-windows-msvc", "x86_64-pc-windows-gnu"]:
    test "PE " & target & ": two notes merged, the padding skipped":
      let image = buildPe("pe-" & target, target, [
        noteUnit([testProtocol, configSchemaProtocol]),
        noteUnit([configSchemaProtocol, completionScriptProtocol])])
      let p = readExecProtocols(image)
      check p.format == ifPe
      check p.ids == @[completionScriptProtocol, configSchemaProtocol,
        testProtocol]
      check p.sources == @[nsPeSection, nsPeSection]
      check p.diagnostics.len == 0

  test "another owner is not a note":
    let image = buildPe("pe-other", "x86_64-pc-windows-gnu",
      [otherOwnerUnit(ofPe, [testProtocol])])
    check readExecProtocols(image, withoutScan()).ids.len == 0
    check readExecProtocols(image).documents.len == 0

suite "WebAssembly modules":

  test "two notes merged into one custom section":
    let image = buildWasm("wasm", [noteUnit([testProtocol]),
      noteUnit([helpJsonProtocol, testProtocol])])
    check fileHas(image, wasmCustomSectionName)
    let p = readExecProtocols(image)
    check p.format == ifWasm
    check p.ids == @[helpJsonProtocol, testProtocol]
    check p.sources == @[nsWasmSection, nsWasmSection]
    check p.diagnostics.len == 0

  test "another owner is not a note":
    let image = buildWasm("wasm-other", [otherOwnerUnit(ofWasm, [testProtocol])])
    check readExecProtocols(image, withoutScan()).ids.len == 0
    check readExecProtocols(image).documents.len == 0

  test "a removed custom section leaves no note":
    let image = buildWasm("wasm-removed", [noteUnit([testProtocol])])
    let stripped = buildDir("wasm-removed-out") / "image.wasm"
    discard mustRun(llvm("llvm-objcopy"), ["--remove-section",
      wasmCustomSectionName, image, stripped])
    let p = readExecProtocols(stripped)
    check p.ids.len == 0
    check p.documents.len == 0

suite "when the scan runs, and what it skips":

  for format in ObjectFormat:
    test $format & ": a document carried as data is found beside another " &
        "owner's note, whose descriptor is not":
      let text = docText("1", helpJsonProtocol)
      let image = buildFor(format, "scan-beside-other-" & $format, [
        otherOwnerUnit(format, [testProtocol]), textUnit(text)])
      let bytes = readFile(image)
      let at = bytes.find(text)
      check at >= 0
      check bytes.find(text, at + 1) < 0
      let p = readExecProtocols(image)
      check p.ids == @[helpJsonProtocol]
      check p.sources == @[nsScan]
      check p.diagnostics.len == 0
      # The scan reads each stretch between skipped descriptors on its own;
      # the offset it reports is still the document's place in the file.
      check p.documents.len == 1 and p.documents[0].offset == int64(at)

    test $format & ": a malformed record of the accepted owner keeps the " &
        "scan off":
      # The descriptor's NUL overwritten: descsz still counts it.
      var noNul = formatRecord(docText("1", completeRequestProtocol))
      noNul[^4 .. ^1] = "xxxx"
      let text = docText("1", helpJsonProtocol)
      let image = buildFor(format, "scan-off-malformed-" & $format, [
        rawUnit(format, noNul), textUnit(text)])
      check fileHas(image, text)
      let p = readExecProtocols(image)
      check p.ids.len == 0
      check p.documents.len == 0
      check p.kinds == @[dkMalformedRecord]

  test "every kind of malformed or unread record of the accepted owner " &
      "keeps the scan off (ELF)":
    let text = docText("1", helpJsonProtocol)
    var pastEnd = formatRecord(formatDocument([completeRequestProtocol]))
    pastEnd[4 ..< 8] = "\0\x10\0\0"      # descsz 4096: past the section
    for (name, record, kind) in [
        ("document", formatRecord(docText("1", "test/2\r")),
         dkMalformedDocument),
        ("major", formatRecord(docText("2", testProtocol)), dkUnknownMajor),
        ("past-end", pastEnd, dkMalformedRecord)]:
      let image = buildElf("scan-off-" & name, "x86_64-linux-gnu",
        [rawUnit(ofElf, record), textUnit(text)])
      checkpoint name
      check fileHas(image, text)
      let p = readExecProtocols(image)
      check p.ids.len == 0
      check p.documents.len == 0
      check p.kinds == @[kind]

suite "the owner the UAPI group may register":

  test "an FDO record is read only when the caller accepts it":
    const fdoTypeForTest = 0x45585052'u32
      ## Not a registered type: the UAPI group has registered none yet.
    let image = buildElf("elf-fdo", "x86_64-linux-gnu", [rawUnit(ofElf,
      formatRecord(formatDocument([testProtocol]), owner = fdoOwner,
        noteKind = fdoTypeForTest))])
    check readExecProtocols(image, withoutScan()).ids.len == 0
    var opts = withoutScan()
    opts.extraOwners.add(AcceptedOwner(name: fdoOwner,
      noteType: fdoTypeForTest))
    let p = readExecProtocols(image, opts)
    check p.ids == @[testProtocol]
    check p.sources == @[nsElfSection]

suite "malformed records and documents in real images":

  proc malformedSection(big: bool): string =
    ## Records one after another: some good, some malformed, and last one
    ## whose descriptor runs past the section.
    let good = formatRecord(formatDocument([testProtocol]), big)
    let crDoc = formatRecord(docText("1", "test/2\r"), big)   # a CR
    var noNul = formatRecord(docText("1", "help-json/1"), big)
    # Overwrite the descriptor's NUL and padding: descsz still counts the
    # NUL, which is now a byte of the document.
    let docLen = docText("1", "help-json/1").len
    for i in 24 + docLen ..< noNul.len:
      noNul[i] = 'x'
    let other = formatRecord(formatDocument([configSchemaProtocol]), big,
      owner = "OTHERPROT")
    let mixed = formatRecord(docText("1", "Not An Id", "future-thing/1",
      "test/7", "help-json/1"), big)
    let major2 = formatRecord(docText("2", "completion-script/1"), big)
    var pastEnd = formatRecord(formatDocument([completeRequestProtocol]), big)
    # descsz claims 4096 bytes; the section ends with this record.
    let w = if big: "\0\0\x10\0" else: "\0\x10\0\0"
    pastEnd[4 ..< 8] = w
    good & crDoc & noNul & other & mixed & major2 & pastEnd

  for (target, big) in [("x86_64-linux-gnu", false),
                        ("powerpc64-linux-gnu", true)]:
    test "ignored and reported, the rest used (" & target & ")":
      let image = buildElf("elf-malformed-" & target, target,
        [rawUnit(ofElf, malformedSection(big))])
      let p = readExecProtocols(image)
      check p.ids == @[helpJsonProtocol, testProtocol]
      check p.sources == @[nsElfSection, nsElfSection]
      check p.kinds == @[dkMalformedDocument, dkMalformedRecord, dkBadIdLine,
        dkUnknownMajor, dkMalformedRecord]
      let lines = p.diagnosticLines
      check lines.len == 5
      for l in lines:
        check l.startsWith(image & ": offset 0x")
      check "control-byte" in lines[0]
      check "NUL" in lines[1]
      check "Not An Id" in lines[2]
      check "runs past" in lines[4]
      # The unknown ids (future-thing/1, test/7) are dropped silently.
      for l in lines:
        check "future-thing" notin l
        check "test/7" notin l
      # A record of the accepted owner was there, so the scan did not run,
      # although the other owner's record holds a valid document.
      check not p.foundByScan
      check configSchemaProtocol notin p.ids

  test "the earlier test protocol test/1 is not known and reads as none":
    # test/2 replaced test/1; nothing answers or asks for test/1, so a note
    # that lists it declares no test protocol, and dropping it is silent,
    # as for every well-formed id the reader does not know.
    check "test/1" notin knownProtocolIds
    check testProtocol == "test/2"
    let image = buildElf("elf-old-test-id", "x86_64-linux-gnu",
      [noteUnit(["test/1", helpJsonProtocol])])
    let p = readExecProtocols(image)
    check p.ids == @[helpJsonProtocol]
    check not p.answers(testProtocol)
    check p.diagnosticLines.len == 0
    let only = buildElf("elf-only-old-test-id", "x86_64-linux-gnu",
      [noteUnit(["test/1"])])
    let q = readExecProtocols(only)
    check q.ids.len == 0
    check not q.answers(testProtocol)
    check q.diagnosticLines.len == 0

  test "an unknown id is kept when the caller knows it":
    let image = buildElf("elf-known-extra", "x86_64-linux-gnu",
      [noteUnit(["gtest/1", testProtocol])])
    check readExecProtocols(image).ids == @[testProtocol]
    check readExecProtocols(image, ReadOptions(extraKnownIds: @["gtest/1"])).ids ==
      @["gtest/1", testProtocol]
    let opts = ReadOptions(acceptUnknownIds: true)
    check readExecProtocols(image, opts).ids == @["gtest/1", testProtocol]

suite "a hostile image cannot make the reader read outside it":

  test "truncations and corruptions of every format":
    let images = [
      buildElf("hostile-elf64", "x86_64-linux-gnu", [noteUnit([testProtocol])]),
      buildElf("hostile-elf32be", "powerpc-linux-gnu", [noteUnit([testProtocol])]),
      buildMachO("hostile-macho", "arm64", [noteUnit([testProtocol])]),
      buildPe("hostile-pe", "x86_64-pc-windows-msvc", [noteUnit([testProtocol])]),
      buildWasm("hostile-wasm", [noteUnit([testProtocol])])]
    var reads = 0
    for path in images:
      let full = readFile(path)
      check readExecProtocolsFrom(full, path).ids == @[testProtocol]
      # Prefixes: tables and records cut off anywhere in the first 4 KiB
      # (where the headers and, in these small images, the notes are), and
      # every 61st length after that. Each read of a prefix scans it, so
      # every length of a large image would be quadratic.
      var n = 0
      while n < full.len:
        discard readExecProtocolsFrom(full.toOpenArray(0, n - 1), path)
        inc reads
        n += (if n < 4096: 1 else: 61)
      # Every 4-byte word of the headers and notes set to all-ones, which
      # turns offsets, sizes and counts into the largest values.
      var i = 0
      while i + 4 <= full.len:
        var bad = full
        for k in 0 .. 3:
          bad[i + k] = '\xff'
        discard readExecProtocolsFrom(bad, path)
        inc reads
        i += 4
    checkpoint $reads & " reads"
    check reads > 1000

  test "a thousand section headers naming one note region (constructed)":
    # Without a bound every header would walk the region again and keep
    # every record in it again: a million documents from a 200 KiB file.
    proc le(v: uint64; n: int): string =
      result = newString(n)
      for i in 0 ..< n:
        result[i] = char((v shr (8 * i)) and 0xFF)
    let rec = formatRecord(formatDocument([testProtocol]))
    var region = ""
    while region.len + rec.len <= 64 * 1024:
      region.add(rec)
    let records = region.len div rec.len
    const headers = 1000
    let regionAt = 64'u64
    let shoff = regionAt + uint64(region.len)
    var image = "\x7fELF\x02\x01\x01" & repeat('\0', 9) &
      le(2, 2) & le(62, 2) & le(1, 4) & le(0, 8) & le(0, 8) & le(shoff, 8) &
      le(0, 4) & le(64, 2) & le(56, 2) & le(0, 2) & le(64, 2) &
      le(uint64(headers), 2) & le(0, 2)                  # Elf64_Ehdr, x86_64
    check image.len == 64
    image.add(region)
    for i in 0 ..< headers:
      image.add(le(0, 4) & le(7, 4) & le(2, 8) & le(0, 8) & le(regionAt, 8) &
        le(uint64(region.len), 8) & le(0, 4) & le(0, 4) & le(4, 8) &
        le(0, 8))                                # Elf64_Shdr, SHT_NOTE
    let p = readExecProtocolsFrom(image, "repeated.elf")
    checkpoint $p.documents.len & " documents of " & $records & " records"
    check p.ids == @[testProtocol]
    # The budget is twice the file's size, and the file is about twice the
    # region: the region is walked about four times, not a thousand.
    check p.documents.len >= records
    check p.documents.len <= 5 * records
    check p.kinds == @[dkMalformedImage]
    check "overlap or repeat" in p.diagnosticLines[0]
