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
## The suites "constructed ELF images", "constructed Mach-O images" and
## "constructed WebAssembly modules" build small images byte by byte in the
## same way, each following its format's public layout, for what the
## toolchains here do not write: notes padded to 8 bytes (the gABI's 64-bit
## notes), extended section numbering, section headers in another order
## than their sections, a 64-bit big-endian Mach-O file, a zero-fill section
## or one of another segment named ``__xproto``, a WebAssembly size written
## as a padded LEB128, and the inconsistent tables a reader must report
## rather than read.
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
        ("document", formatRecord(docText("1", "test/1\r")),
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
    let crDoc = formatRecord(docText("1", "test/1\r"), big)   # a CR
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

  test "an unknown id is kept when the caller knows it":
    let image = buildElf("elf-known-extra", "x86_64-linux-gnu",
      [noteUnit(["gtest/1", testProtocol])])
    check readExecProtocols(image).ids == @[testProtocol]
    check readExecProtocols(image, ReadOptions(extraKnownIds: @["gtest/1"])).ids ==
      @["gtest/1", testProtocol]
    let opts = ReadOptions(acceptUnknownIds: true)
    check readExecProtocols(image, opts).ids == @["gtest/1", testProtocol]

# ---------------------------------------------------------------------------
# Constructed images: the edges of each format that the toolchains here do
# not produce (see the header).

proc word(v: uint64; n: int; big = false): string =
  ## ``v`` as an ``n``-byte unsigned integer in the given byte order.
  result = newString(n)
  for i in 0 ..< n:
    let shift = if big: 8 * (n - 1 - i) else: 8 * i
    result[i] = char((v shr shift) and 0xFF)

type ElfNotes = object
  ## A note section (``SHT_NOTE``) or a ``PT_NOTE`` segment of a
  ## constructed ELF image, ``size`` bytes at ``at`` in its region.
  at, size, align: uint64

proc constructedElf(region: string; sections: openArray[ElfNotes] = [];
                    segments: openArray[ElfNotes] = [];
                    extendedNumbering = false): string =
  ## A 64-bit little-endian ELF image (x86_64): the ELF header, the program
  ## headers (``segments``), the section headers (a null section, then
  ## ``sections``) and ``region`` last. With ``extendedNumbering`` the
  ## header's section count is 0 and the null section's ``sh_size`` holds
  ## it, as the gABI specifies for files with many sections.
  let phoff = if segments.len > 0: 64'u64 else: 0'u64
  let shoff = if sections.len > 0: 64'u64 + 56'u64 * uint64(segments.len)
              else: 0'u64
  let shnum = if sections.len > 0: sections.len + 1 else: 0
  let regionAt = 64'u64 + 56'u64 * uint64(segments.len) +
    64'u64 * uint64(shnum)
  result = "\x7fELF\x02\x01\x01" & repeat('\0', 9) & word(2, 2) &
    word(62, 2) & word(1, 4) & word(0, 8) & word(phoff, 8) & word(shoff, 8) &
    word(0, 4) & word(64, 2) & word(56, 2) & word(uint64(segments.len), 2) &
    word(64, 2) & word(if extendedNumbering: 0'u64 else: uint64(shnum), 2) &
    word(0, 2)                                         # Elf64_Ehdr
  for s in segments:
    result.add(word(4, 4) & word(4, 4) & word(regionAt + s.at, 8) &
      word(0, 8) & word(0, 8) & word(s.size, 8) & word(s.size, 8) &
      word(s.align, 8))                                # Elf64_Phdr, PT_NOTE
  if sections.len > 0:
    result.add(repeat('\0', 32) &
      word(if extendedNumbering: uint64(shnum) else: 0'u64, 8) &
      repeat('\0', 24))                                # the null section
    for s in sections:
      result.add(word(0, 4) & word(7, 4) & word(2, 8) & word(0, 8) &
        word(regionAt + s.at, 8) & word(s.size, 8) & word(0, 4) & word(0, 4) &
        word(s.align, 8) & word(0, 8))                 # Elf64_Shdr, SHT_NOTE
  doAssert uint64(result.len) == regionAt
  result.add(region)

proc noteRecord(owner: string; namesz: int; kind: uint32; desc: string;
                align = 4): string =
  ## A note record built field by field, as it lies at the start of a
  ## section whose notes are padded to ``align``: ``owner``'s bytes in a
  ## name field of ``namesz`` bytes, then ``desc``, each padded to ``align``.
  result = word(uint64(namesz), 4) & word(uint64(desc.len), 4) &
    word(kind, 4) & owner
  while result.len < 12 + namesz or result.len mod align != 0:
    result.add('\0')
  result.add(desc)
  while result.len mod align != 0:
    result.add('\0')

type MachOSection = object
  sectname, segname: string
  flags: uint32
  offset: int
    ## -1: the section's data, placed after the load commands.

proc constructedMachO(data: string; sections: openArray[MachOSection];
                      big = false; wide = true; nsects = -1;
                      cmdsize = -1): string =
  ## A thin Mach-O image (<mach-o/loader.h>): a ``mach_header`` or
  ## ``mach_header_64``, one segment command holding ``sections``, and
  ## ``data``, which each section names unless it gives an ``offset``.
  ## ``nsects`` and ``cmdsize`` override the segment command's fields.
  proc name16(s: string): string = s & repeat('\0', 16 - s.len)
  let header = if wide: 32 else: 28
  let segHdr = if wide: 72 else: 56
  let sectSize = if wide: 80 else: 68
  let size = segHdr + sectSize * sections.len
  let dataAt = header + size
  let w = proc (v: int; n = 4): string = word(uint64(v), n, big)
  result = w(if wide: 0xFEEDFACF else: 0xFEEDFACE) & w(0x0100000C) & w(0) &
    w(2) & w(1) & w(size) & w(0) & (if wide: w(0) else: "")
  result.add(w(if wide: 0x19 else: 0x1) &
    w(if cmdsize >= 0: cmdsize else: size) & name16("__TEXT"))
  let n = if wide: 8 else: 4
  result.add(w(0, n) & w(dataAt + data.len, n) & w(0, n) &
    w(dataAt + data.len, n) &
    w(5) & w(5) & w(if nsects >= 0: nsects else: sections.len) & w(0))
  for s in sections:
    let offset = if s.offset >= 0: s.offset else: dataAt
    result.add(name16(s.sectname) & name16(s.segname) & w(0, n) &
      w(data.len, n) & w(offset) & w(2) & w(0) & w(0) & w(int(s.flags)) &
      w(0) & w(0) & (if wide: w(0) else: ""))
  doAssert result.len == dataAt
  result.add(data)

proc xproto(flags = 0'u32; segname = machoSegmentName): MachOSection =
  MachOSection(sectname: machoSectionName, segname: segname, flags: flags,
    offset: -1)

proc constructedWasm(sections: openArray[(int, string)]): string =
  ## A WebAssembly module (version 1) of the given sections, each an id and
  ## its bytes after the size; the size is a one-byte LEB128 unless the
  ## bytes are 128 or more long.
  result = "\0asm" & word(1, 4)
  for (id, bytes) in sections:
    result.add(char(id))
    var n = bytes.len
    while true:
      let b = n and 0x7F
      n = n shr 7
      if n == 0:
        result.add(char(b))
        break
      result.add(char(b or 0x80))
    result.add(bytes)

proc wasmName(s: string): string = char(s.len) & s

suite "constructed ELF images":

  test "a record of the accepted owner with another type is not a note":
    let doc = formatDocument([testProtocol])
    let image = constructedElf(formatRecord(doc, noteKind = 2),
      [ElfNotes(at: 0, size: uint64(formatRecord(doc).len), align: 4)])
    check readExecProtocolsFrom(image, "type2.elf", withoutScan()).ids.len == 0
    let p = readExecProtocolsFrom(image, "type2.elf")
    check p.format == ifElf
    check p.documents.len == 0
    check p.diagnostics.len == 0

  test "an owner that only starts with EXECPROTO is not the owner":
    # namesz 10, as for EXECPROTO, but the tenth byte is not the NUL.
    let rec = noteRecord("EXECPROTOX", 10, 1,
      formatDocument([testProtocol]) & "\0")
    check rec.len == formatRecord(formatDocument([testProtocol])).len
    let image = constructedElf(rec, [ElfNotes(at: 0, size: uint64(rec.len),
      align: 4)])
    check readExecProtocolsFrom(image, "x.elf", withoutScan()).ids.len == 0
    let p = readExecProtocolsFrom(image, "x.elf")
    check p.documents.len == 0
    check p.diagnostics.len == 0

  test "a record with an empty descriptor is a malformed record":
    let rec = noteRecord(noteOwner, 10, 1, "")
    check rec.len == 24
    let image = constructedElf(rec, [ElfNotes(at: 0, size: 24, align: 4)])
    let p = readExecProtocolsFrom(image, "empty.elf")
    check p.documents.len == 0
    check p.kinds == @[dkMalformedRecord]
    check "NUL" in p.diagnosticLines[0]

  test "a section that runs past the end of the file is read as far as " &
      "it lies in it":
    let rec = formatRecord(formatDocument([testProtocol]))
    let image = constructedElf(rec, [ElfNotes(at: 0,
      size: uint64(rec.len) + 4096, align: 4)])
    let p = readExecProtocolsFrom(image, "long.elf")
    check p.ids == @[testProtocol]
    check p.sources == @[nsElfSection]
    check p.kinds == @[dkMalformedImage]
    check "past the end of the file" in p.diagnosticLines[0]

  test "a note of no name and no descriptor ends a section":
    # Twelve bytes: namesz 0, descsz 0, type 1; a whole note.
    let rec = formatRecord(formatDocument([testProtocol]))
    let region = rec & noteRecord("", 0, 1, "")
    check region.len == rec.len + 12
    let image = constructedElf(region, [ElfNotes(at: 0,
      size: uint64(region.len), align: 4)])
    let p = readExecProtocolsFrom(image, "empty-note.elf")
    check p.ids == @[testProtocol]
    check p.diagnostics.len == 0

  test "notes in a section or segment aligned to 8 are padded to 8":
    # A note whose name (6 bytes) and descriptor (4 bytes) end at different
    # places with 4- and 8-byte padding, then two records, the first of
    # which ends 4 bytes short of a multiple of 8.
    let foreign = noteRecord("LINUX", 6, 1, "abcd", align = 8)
    check foreign.len == 32
    let first = formatRecord(formatDocument([testProtocol]))
    check first.len mod 8 == 4
    let region = foreign & first & "\0\0\0\0" &
      formatRecord(formatDocument([helpJsonProtocol]))
    let notes = ElfNotes(at: 0, size: uint64(region.len), align: 8)
    for (what, image, source) in [
        ("section", constructedElf(region, sections = [notes]), nsElfSection),
        ("segment", constructedElf(region, segments = [notes]), nsElfSegment)]:
      checkpoint what
      let p = readExecProtocolsFrom(image, "align8.elf")
      check p.ids == @[helpJsonProtocol, testProtocol]
      check p.sources == @[source, source]
      check p.diagnostics.len == 0

  test "notes in a section aligned otherwise are padded to 4":
    let first = formatRecord(formatDocument([testProtocol]))
    check first.len mod 8 == 4
    let region = first & formatRecord(formatDocument([helpJsonProtocol]))
    for align in [0'u64, 1, 2, 4, 16]:
      checkpoint "alignment " & $align
      let image = constructedElf(region, [ElfNotes(at: 0,
        size: uint64(region.len), align: align)])
      let p = readExecProtocolsFrom(image, "align.elf")
      check p.ids == @[helpJsonProtocol, testProtocol]
      check p.diagnostics.len == 0

  test "extended section numbering: the count in section 0":
    let rec = formatRecord(formatDocument([testProtocol]))
    let image = constructedElf(rec, [ElfNotes(at: 0, size: uint64(rec.len),
      align: 4)], extendedNumbering = true)
    let p = readExecProtocolsFrom(image, "extended.elf")
    check p.ids == @[testProtocol]
    check p.sources == @[nsElfSection]
    check p.diagnostics.len == 0

  test "descriptors are skipped whatever the order of the section headers":
    # Two notes of another owner, listed by section headers in the reverse
    # of their order in the file, and a document carried as data after
    # them: the scan finds that document only.
    let a = formatRecord(formatDocument([testProtocol]), owner = "OTHERPROT")
    let b = formatRecord(formatDocument([configSchemaProtocol]),
      owner = "OTHERPROT")
    let text = docText("1", helpJsonProtocol)
    let region = a & b & text
    let image = constructedElf(region, [
      ElfNotes(at: uint64(a.len), size: uint64(b.len), align: 4),
      ElfNotes(at: 0, size: uint64(a.len), align: 4)])
    let p = readExecProtocolsFrom(image, "reversed.elf")
    check p.ids == @[helpJsonProtocol]
    check p.sources == @[nsScan]
    check p.diagnostics.len == 0

  test "a section count from section 0 that the file cannot hold":
    # The count is a 64-bit field there; times the entry size it would wrap
    # around to 64 bytes, which the file holds.
    let rec = formatRecord(formatDocument([testProtocol]))
    var image = constructedElf(rec, [ElfNotes(at: 0, size: uint64(rec.len),
      align: 4)], extendedNumbering = true)
    image[64 + 0x20 ..< 64 + 0x28] = word((1'u64 shl 58) + 1, 8)
    let p = readExecProtocolsFrom(image, "count.elf")
    check p.kinds == @[dkMalformedImage]
    check "section header table" in p.diagnosticLines[0]

  test "a program header table whose entries are shorter than a header":
    let rec = formatRecord(formatDocument([testProtocol]))
    var image = constructedElf(rec, segments = [ElfNotes(at: 0,
      size: uint64(rec.len), align: 4)])
    check readExecProtocolsFrom(image, "ph.elf").sources == @[nsElfSegment]
    image[0x36 ..< 0x38] = word(8, 2)          # e_phentsize 8, not 56
    let p = readExecProtocolsFrom(image, "ph.elf")
    check p.kinds == @[dkMalformedImage]
    check "program header table" in p.diagnosticLines[0]

suite "constructed Mach-O images":

  test "the four kinds of thin image: 32 and 64 bits, either byte order":
    for big in [false, true]:
      for wide in [false, true]:
        checkpoint "big " & $big & ", wide " & $wide
        let rec = formatRecord(formatDocument([testProtocol]), big)
        let p = readExecProtocolsFrom(constructedMachO(rec, [xproto()], big,
          wide), "thin.macho")
        check p.format == ifMachO
        check p.ids == @[testProtocol]
        check p.sources == @[nsMachOSection]
        check p.diagnostics.len == 0

  test "only the section __xproto of the segment __TEXT is read":
    let rec = formatRecord(formatDocument([testProtocol]))
    let p = readExecProtocolsFrom(constructedMachO(rec,
      [xproto(segname = "__DATA")]), "data.macho")
    check p.format == ifMachO
    # Not a section the reader reads: the scan finds the document.
    check p.sources == @[nsScan]
    check p.diagnostics.len == 0

  test "a zero-fill section has no bytes in the file and is not read":
    for flags in [0x1'u32, 0xC, 0x12]:
      checkpoint "flags " & $flags
      var s = xproto(flags)
      s.offset = 0                  # what a zero-fill section holds
      let p = readExecProtocolsFrom(constructedMachO(repeat('\xff', 64), [s]),
        "zerofill.macho")
      check p.format == ifMachO
      check p.documents.len == 0
      check p.diagnostics.len == 0

  test "a segment command that lists more sections than it holds":
    let rec = formatRecord(formatDocument([testProtocol]))
    let p = readExecProtocolsFrom(constructedMachO(rec, [xproto()],
      nsects = 2), "nsects.macho")
    check p.kinds == @[dkMalformedImage]
    check "more sections than it holds" in p.diagnosticLines[0]
    # The section was not read; the scan finds the document.
    check p.sources == @[nsScan]

  test "a load command shorter than its own header":
    let rec = formatRecord(formatDocument([testProtocol]))
    let p = readExecProtocolsFrom(constructedMachO(rec, [xproto()],
      cmdsize = 4), "cmdsize.macho")
    check p.kinds == @[dkMalformedImage]
    check "load command 0 has an impossible size 4" in p.diagnosticLines[0]

  test "a universal file: each document names its slice and its place":
    proc be(v: int): string = word(uint64(v), 4, big = true)
    let a = constructedMachO(formatRecord(formatDocument([testProtocol])),
      [xproto()])
    let b = constructedMachO(formatRecord(formatDocument([helpJsonProtocol]),
      bigEndian = true), [xproto()], big = true, wide = false)
    let aAt = 4096
    let bAt = 8192
    var fat = be(0xCAFEBABE) & be(3) &
      be(0x0100000C) & be(0) & be(aAt) & be(a.len) & be(12) &
      be(0x12) & be(0) & be(bAt) & be(b.len) & be(12) &
      be(7) & be(3) & be(bAt) & be(0) & be(12)         # an empty slice
    fat.add(repeat('\0', aAt - fat.len) & a)
    fat.add(repeat('\0', bAt - fat.len) & b)
    let p = readExecProtocolsFrom(fat, "fat.macho")
    check p.format == ifMachOUniversal
    check p.slices.len == 2
    check p.slices[0].ids == @[testProtocol]
    check p.slices[1].ids == @[helpJsonProtocol]
    check p.documents.len == 2
    for k, d in p.documents:
      checkpoint "document " & $k
      check d.slice == k
      check d.offset == int64([aAt, bAt][k] + [a.len, b.len][k] - formatRecord(
        formatDocument([[testProtocol, helpJsonProtocol][k]])).len)
    # The slice of no bytes holds no image: reported, not listed.
    check p.kinds == @[dkMalformedImage]
    check "slice 2" in p.diagnosticLines[0]

suite "constructed WebAssembly modules":

  test "a section size written as a padded five-byte LEB128":
    let rec = formatRecord(formatDocument([testProtocol]))
    let payload = wasmName(wasmCustomSectionName) & rec
    let n = payload.len
    check n < 128
    let module = "\0asm" & word(1, 4) & "\0" & char(n or 0x80) &
      "\x80\x80\x80\0" & payload
    let p = readExecProtocolsFrom(module, "padded.wasm")
    check p.format == ifWasm
    check p.ids == @[testProtocol]
    check p.sources == @[nsWasmSection]
    check p.diagnostics.len == 0

  test "only a custom section named exactly exec-protocols is read":
    let rec = formatRecord(formatDocument([testProtocol]))
    for (id, name) in [(0, wasmCustomSectionName & "-other"),
                       (0, wasmCustomSectionName & "\0"),
                       (1, wasmCustomSectionName)]:
      checkpoint $id & " " & escape(name)
      let p = readExecProtocolsFrom(
        constructedWasm([(id, wasmName(name) & rec)]), "other.wasm")
      check p.format == ifWasm
      # Not a section the reader reads: the scan finds the document.
      check p.sources == @[nsScan]
      check p.diagnostics.len == 0
    let p = readExecProtocolsFrom(constructedWasm([
      (0, wasmName(wasmCustomSectionName) & rec)]), "exact.wasm")
    check p.sources == @[nsWasmSection]

  test "a module of another binary version is not read as WebAssembly":
    let rec = formatRecord(formatDocument([testProtocol]))
    var module = constructedWasm([(0, wasmName(wasmCustomSectionName) & rec)])
    module[4] = '\x02'
    let p = readExecProtocolsFrom(module, "v2.wasm")
    check p.format == ifUnknown
    check p.sources == @[nsScan]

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
