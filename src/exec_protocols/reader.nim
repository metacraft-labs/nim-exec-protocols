## exec_protocols/reader: read the protocols a program answers from its
## file, without running it.
##
## ``readExecProtocols(path)`` returns the union of the protocol ids that
## the image's notes list. It reads every format on every host: a Linux host
## reads a macOS or Windows image, and a cross-compiled image is read like
## any other. It never runs, loads or links the image.
##
## How an image is read
## ====================
##
## 1. **Sections.** The reader parses the image's format and collects every
##    record (``exec_protocols/record``) with an accepted owner and type:
##
##    * ELF, 32 and 64 bits, either byte order: every note in every
##      ``SHT_NOTE`` section, or in the ``PT_NOTE`` segments when the image
##      has no usable section headers (``strip --strip-sections`` and some
##      packers drop them). A note section or segment aligned to 8 uses
##      8-byte padding, as the gABI's 64-bit notes do.
##    * Mach-O, 32 and 64 bits, either byte order: the section
##      ``__TEXT,__xproto``; in a universal file, per slice (``slices``).
##    * PE: every section ``.xproto``.
##    * WebAssembly: every custom section ``exec-protocols``.
##
##    Zero bytes after the last record of a section are padding (a PE
##    section's raw data is padded to the file alignment).
## 2. **Scan.** Only when step 1 found no record of an accepted owner and
##    type, valid or malformed, the reader scans the bytes for the magic
##    ``exec-protocols/`` and reads from there to the first empty line. It
##    skips the descriptor bytes of every well-formed note record step 1
##    walked, whatever its owner: a record's descriptor is the document's own
##    bytes, so without the skip a note under another owner would be found
##    by the scan instead. An occurrence that does not give a document is
##    skipped without a report; the scan needs no format knowledge, so it
##    also reads text images (JavaScript). A document found so has
##    ``source == nsScan``: the scan can find a document that an image
##    merely carries as data.
## 3. **Merge.** The image's protocols are the union of the ids of every
##    valid document; a repeated id counts once, and the order of the notes
##    means nothing (``ids`` is sorted).
##
## Validation
## ==========
##
## A record whose descriptor runs past its section or has no NUL at its end
## is malformed; a document that ``exec_protocols/payload`` does not accept
## is malformed. A malformed record or document is ignored and reported in
## ``diagnostics`` with its file offset, and the rest of the image is used. A
## document whose header names an unknown major is ignored and reported. An
## id line that does not match the id grammar is ignored and reported. A
## well-formed id that is neither in ``knownProtocolIds`` nor in
## ``ReadOptions.extraKnownIds`` is ignored without a report. A table of the image's own (a section header that points past
## the end of the file, say) is reported as ``dkMalformedImage`` and read
## only as far as it lies in the file.
##
## Every offset and length taken from the file is checked against the file's
## size before it is used, in 64-bit unsigned arithmetic, so a hostile image
## cannot make the reader read outside it or overflow an index. The work is
## linear in the file's size too: step 1 walks at most twice the file's
## bytes of note sections (a hostile image can point many section headers
## at one region; the rest is reported once and not read), and the scan
## looks at each byte a bounded number of times. The reader raises only
## when the file cannot be opened or mapped.
##
## Imports: ``std/memfiles`` to map the file instead of copying it into
## memory (an image can be large; the scan reads all of it),
## ``std/algorithm`` to sort the merged ids, and this package's ``ids``,
## ``payload`` and ``record``. The C backend only: the JavaScript backend
## has no files to map.

import std/[algorithm, memfiles]
import ./[ids, payload, record]

{.push raises: [].}

type
  ImageFormat* = enum
    ## The object format the reader recognised.
    ifUnknown = "unknown"
      ## None; only the scan reads such an image (a text image, say).
    ifElf = "elf"
    ifMachO = "mach-o"
    ifMachOUniversal = "mach-o-universal"
    ifPe = "pe"
    ifWasm = "wasm"

  NoteSource* = enum
    ## Where a document was found.
    nsElfSection = "elf-section"
    nsElfSegment = "elf-segment"
    nsMachOSection = "mach-o-section"
    nsPeSection = "pe-section"
    nsWasmSection = "wasm-custom-section"
    nsScan = "scan"

  AcceptedOwner* = object
    ## An owner name and type whose records the reader collects.
    name*: string
    noteType*: uint32

  ReadOptions* = object
    ## How to read an image. The zero value, ``ReadOptions()``, is the
    ## ordinary reader: it knows this library's protocol ids
    ## (``knownProtocolIds``), accepts ``EXECPROTO`` records of type 1 and
    ## scans when the sections hold none. Every field only widens or
    ## narrows that, so a caller sets just the field it needs.
    extraKnownIds*: seq[string]
      ## Ids the caller knows besides ``knownProtocolIds`` (one describing
      ## a foreign test framework, say). Other well-formed ids are dropped
      ## without a report.
    acceptUnknownIds*: bool
      ## Keep every well-formed id, known or not (a tool that prints a
      ## note, for example).
    extraOwners*: seq[AcceptedOwner]
      ## Owners and types accepted besides ``EXECPROTO`` with type 1: add
      ## ``fdoOwner`` with the type the UAPI group registers, once it does.
    skipScan*: bool
      ## Do not scan the bytes when the sections hold no record.

  DiagnosticKind* = enum
    dkMalformedImage = "malformed-image"
      ## A table of the image's format lies outside the file or is
      ## inconsistent; it was read as far as it is usable.
    dkMalformedRecord = "malformed-record"
      ## A record of an accepted owner is malformed and ignored.
    dkMalformedDocument = "malformed-document"
      ## A record's document is malformed and ignored.
    dkUnknownMajor = "unknown-major"
      ## A document of a major this reader does not read is ignored.
    dkBadIdLine = "bad-id-line"
      ## An id line that is not a protocol id is ignored.

  Diagnostic* = object
    kind*: DiagnosticKind
    offset*: int64
      ## The file offset of the record, document or table concerned.
    message*: string

  NoteDocument* = object
    ## One valid document the reader used.
    source*: NoteSource
    offset*: int64
      ## The file offset of its record, or of the document for a scan hit.
    slice*: int
      ## The index of its slice in a universal Mach-O file; -1 otherwise.
    ids*: seq[string]
      ## Its well-formed ids that the caller knows, in document order.

  MachOSlice* = object
    ## One slice of a universal Mach-O file.
    cpuType*, cpuSubtype*: uint32
    offset*, size*: int64
    ids*: seq[string]
      ## The union of the ids of this slice's notes, sorted.

  ExecProtocols* = object
    ## What the reader found in one image.
    image*: string
      ## The path or label the caller gave; diagnostics name it.
    format*: ImageFormat
    ids*: seq[string]
      ## The protocols the image declares: the union of every document's
      ## known ids, sorted, each once.
    documents*: seq[NoteDocument]
    slices*: seq[MachOSlice]
      ## A universal Mach-O file's slices, in file order; empty otherwise.
    diagnostics*: seq[Diagnostic]

func knows(o: ReadOptions; id: string): bool =
  o.acceptUnknownIds or id in knownProtocolIds or id in o.extraKnownIds

func answers*(p: ExecProtocols; id: string): bool =
  ## True when the image declares the protocol ``id``.
  id in p.ids

func foundByScan*(p: ExecProtocols): bool =
  ## True when a document came from the scan rather than from a record; a
  ## caller may treat such a hit with more caution.
  for d in p.documents:
    if d.source == nsScan:
      return true
  false

func hexOffset(v: int64): string =
  const digits = "0123456789abcdef"
  var x = uint64(v)
  if x == 0:
    return "0x0"
  var s = ""
  while x > 0:
    s.add(digits[int(x and 15)])
    x = x shr 4
  result = "0x"
  for i in countdown(s.len - 1, 0):
    result.add(s[i])

func `$`*(d: Diagnostic): string =
  "offset " & hexOffset(d.offset) & ": " & $d.kind & ": " & d.message

func diagnosticLines*(p: ExecProtocols): seq[string] =
  ## One line per diagnostic, naming the image and the offset:
  ## ``<image>: offset 0x...: <kind>: <message>``.
  for d in p.diagnostics:
    result.add(p.image & ": " & $d)

# ---------------------------------------------------------------------------
# Bounded access to the image's bytes.

type
  Reading = object
    ## The state of one read: the options, the results so far, and where
    ## the bytes being parsed lie in the file (a universal slice is parsed
    ## as a thin image at ``base``).
    options: ReadOptions
    result: ExecProtocols
    base: int64
    slice: int
    recordsSeen: int
      ## Records of an accepted owner seen by step 1, valid or not.
    descriptors: seq[tuple[first, stop: uint64]]
      ## The descriptor bytes, ``[first, stop)`` as offsets in the bytes
      ## ``readExecProtocolsFrom`` was given, of every well-formed record
      ## step 1 walked, whatever its owner. The scan does not read them.
      ## At most one per 12 bytes walked, so bounded by the walk budget.
    walkBudget: uint64
      ## How many more bytes of note sections step 1 may walk. A real image's
      ## note sections are disjoint, so they hold at most the file's bytes;
      ## a hostile one can point a thousand section headers at one region,
      ## and without a budget each would be walked (and each record in it
      ## kept) once per header. Set to twice the file's size.
    budgetReported: bool

func fits(d: openArray[char]; at, len: uint64): bool =
  ## True when ``len`` bytes from ``at`` lie inside ``d``.
  at <= uint64(d.len) and len <= uint64(d.len) - at

func rd(d: openArray[char]; at: uint64; size: int; big: bool): uint64 =
  ## The unsigned integer of ``size`` bytes at ``at`` in the given byte
  ## order; 0 when it does not lie inside ``d`` (callers check ``fits``
  ## first, this is the second line of defence).
  if not fits(d, at, uint64(size)):
    return 0
  let a = int(at)
  for i in 0 ..< size:
    let b = uint64(ord(d[a + (if big: i else: size - 1 - i)]))
    result = (result shl 8) or b

func bytesEqual(d: openArray[char]; at: uint64; s: string): bool =
  if not fits(d, at, uint64(s.len)):
    return false
  for i in 0 ..< s.len:
    if d[int(at) + i] != s[i]:
      return false
  true

func fixedName(d: openArray[char]; at: uint64; width: int): string =
  ## A NUL-padded name field of ``width`` bytes, up to its first NUL.
  if not fits(d, at, uint64(width)):
    return ""
  for i in 0 ..< width:
    let c = d[int(at) + i]
    if c == '\0':
      break
    result.add(c)

func alignUp(v: uint64; a: uint64): uint64 =
  (v + a - 1) and not (a - 1)

proc report(r: var Reading; kind: DiagnosticKind; at: uint64;
            message: string) =
  ## Adds a diagnostic. ``at`` may be a value the file claims (a table
  ## offset past its end, up to 2^64-1), so it is saturated, not converted.
  let limit = uint64(high(int64) - r.base)
  let offset = if at > limit: high(int64) else: r.base + int64(at)
  r.result.diagnostics.add(Diagnostic(kind: kind, offset: offset,
    message: message))

proc useDocument(r: var Reading; d: openArray[char]; at: uint64;
                 source: NoteSource; parsed: ParsedDocument) =
  ## Records the problems of a parsed document and, when it is valid, the
  ## document itself. ``at`` is the offset of its record (or of the
  ## document, for a scan hit), relative to the bytes being parsed.
  case parsed.status
  of dsMalformed:
    for p in parsed.problems:
      r.report(dkMalformedDocument, at, $source & " document: " & $p)
  of dsUnknownMajor:
    for p in parsed.problems:
      r.report(dkUnknownMajor, at, $source & " document: " & $p)
  of dsValid:
    var doc = NoteDocument(source: source, offset: r.base + int64(at),
      slice: r.slice)
    for p in parsed.problems:
      r.report(dkBadIdLine, at, $source & " document: " & $p)
    for id in parsed.ids:
      if r.options.knows(id):
        doc.ids.add(id)
    r.result.documents.add(doc)

# ---------------------------------------------------------------------------
# Records.

func ownerIs(d: openArray[char]; nameAt, namesz, kind: uint64;
             o: AcceptedOwner): bool =
  namesz == uint64(o.name.len + 1) and kind == uint64(o.noteType) and
    bytesEqual(d, nameAt, o.name) and
    fits(d, nameAt + uint64(o.name.len), 1) and
    d[int(nameAt) + o.name.len] == '\0'

func acceptedOwner(r: Reading; d: openArray[char]; nameAt, namesz: uint64;
                   kind: uint64): bool =
  if ownerIs(d, nameAt, namesz, kind,
      AcceptedOwner(name: noteOwner, noteType: noteType)):
    return true
  for o in r.options.extraOwners:
    if ownerIs(d, nameAt, namesz, kind, o):
      return true
  false

proc spend(r: var Reading; at, bytes: uint64; source: NoteSource): bool =
  ## Takes ``bytes`` from the walk budget; false, reported once, when the
  ## budget is spent (see ``Reading.walkBudget``).
  if bytes <= r.walkBudget:
    r.walkBudget -= bytes
    return true
  r.walkBudget = 0
  if not r.budgetReported:
    r.budgetReported = true
    r.report(dkMalformedImage, at, $source & ": the image's note sections " &
      "overlap or repeat beyond twice the file's size; the rest are not read")
  false

proc readRecords(r: var Reading; d: openArray[char]; start, size: uint64;
                 big: bool; align: uint64; source: NoteSource) =
  ## Collects the records of accepted owners in the ``size`` bytes at
  ## ``start``: a section or a segment whose notes are padded to ``align``
  ## (4 or 8).
  var stop = start + size
  if not fits(d, start, size):
    r.report(dkMalformedImage, start, $source & " of " & $size &
      " bytes runs past the end of the file; read as far as it lies in it")
    stop = uint64(d.len)
    if start > stop:
      return
  var p = start
  var nonZero = start   # no byte in [p, nonZero) is known to be non-zero
  while p < stop:
    # Zero bytes after the last record are padding. Each byte is looked at
    # once here: ``nonZero`` remembers how far the zeros were checked.
    if nonZero <= p:
      nonZero = p
      while nonZero < stop and d[int(nonZero)] == '\0':
        inc nonZero
      if not r.spend(p, nonZero - p, source):
        break
      if nonZero == stop:
        break
    if stop - p < 12:
      r.report(dkMalformedImage, p, $source &
        ": a note header is cut off by the end of its section")
      break
    let namesz = rd(d, p, 4, big)
    let descsz = rd(d, p + 4, 4, big)
    let kind = rd(d, p + 8, 4, big)
    let nameAt = p + 12
    # Padding is relative to the start of the section, which is aligned:
    # with 4-byte padding the descriptor follows the name rounded up to 4,
    # with 8-byte padding (the gABI's 64-bit notes) it starts at the next
    # multiple of 8.
    let descAt = start + alignUp(nameAt - start + namesz, align)
    let descEnd = descAt + descsz
    let ours = descAt <= stop and r.acceptedOwner(d, nameAt, namesz, kind)
    if descAt > stop or descEnd > stop:
      if ours:
        inc r.recordsSeen
        r.report(dkMalformedRecord, p, $source & ": the descriptor (" &
          $descsz & " bytes) runs past the end of its section")
      else:
        r.report(dkMalformedImage, p, $source & ": a note (namesz " &
          $namesz & ", descsz " & $descsz &
          ") runs past the end of its section; the notes after it are not read")
      break
    if descsz > 0:
      # A well-formed record (it lies in its section): its descriptor is
      # not the scan's, whoever owns it.
      let fileAt = uint64(r.base)
      r.descriptors.add((fileAt + descAt, fileAt + descEnd))
    let next = start + alignUp(descEnd - start, align)
    # Pay for the record's bytes that the zero run above has not paid for
    # already, so every byte of a section is paid once.
    if not r.spend(p, min(next, stop) - max(p, min(nonZero, next)), source):
      break
    if ours:
      inc r.recordsSeen
      if descsz == 0 or d[int(descEnd - 1)] != '\0':
        r.report(dkMalformedRecord, p, $source &
          ": the descriptor does not end with a NUL")
      else:
        let parsed = parseDocument(d.toOpenArray(int(descAt),
          int(descEnd) - 2))
        r.useDocument(d, p, source, parsed)
    p = next

# ---------------------------------------------------------------------------
# ELF. Layout: System V gABI, "ELF Header", "Sections" and "Program Header"
# (https://refspecs.linuxfoundation.org/elf/gabi4+/contents.html).

const
  shtNote = 7'u64
  ptNote = 4'u64

func noteAlign(a: uint64): uint64 =
  ## Notes in a section or segment aligned to 8 are padded to 8; all others
  ## to 4.
  if a == 8: 8 else: 4

proc readElf(r: var Reading; d: openArray[char]): bool =
  ## Reads an ELF image; false when ``d`` is not one.
  if d.len < 16 or not bytesEqual(d, 0, "\x7fELF"):
    return false
  r.result.format = ifElf
  let wide = d[4] == '\x02'
  let big = d[5] == '\x02'
  if d[4] notin {'\x01', '\x02'} or d[5] notin {'\x01', '\x02'}:
    r.report(dkMalformedImage, 4, "unknown ELF class or data encoding")
    return true
  let ehsize = if wide: 64'u64 else: 52'u64
  if not fits(d, 0, ehsize):
    r.report(dkMalformedImage, 0, "the ELF header is cut off")
    return true
  let phoff = if wide: rd(d, 0x20, 8, big) else: rd(d, 0x1C, 4, big)
  let shoff = if wide: rd(d, 0x28, 8, big) else: rd(d, 0x20, 4, big)
  let phentsize = rd(d, if wide: 0x36 else: 0x2A, 2, big)
  let phnum = rd(d, if wide: 0x38 else: 0x2C, 2, big)
  let shentsize = rd(d, if wide: 0x3A else: 0x2E, 2, big)
  var shnum = rd(d, if wide: 0x3C else: 0x30, 2, big)
  let minSh = if wide: 64'u64 else: 40'u64
  let minPh = if wide: 56'u64 else: 32'u64

  var sectionsUsable = false
  if shoff != 0:
    if shentsize < minSh or not fits(d, shoff, minSh):
      r.report(dkMalformedImage, shoff,
        "the section header table lies outside the file; reading segments")
    else:
      if shnum == 0:
        # Extended numbering: the count is section 0's sh_size.
        shnum = rd(d, shoff + (if wide: 0x20'u64 else: 0x14'u64),
          if wide: 8 else: 4, big)
      if shnum > 0 and shnum <= uint64(d.len) div shentsize and
          fits(d, shoff, shnum * shentsize):
        sectionsUsable = true
      elif shnum > 0:
        r.report(dkMalformedImage, shoff, "the section header table (" &
          $shnum & " entries) runs past the end of the file; reading segments")
  if sectionsUsable:
    for i in 0'u64 ..< shnum:
      let h = shoff + i * shentsize
      if rd(d, h + 4, 4, big) != shtNote:
        continue
      let offset = if wide: rd(d, h + 0x18, 8, big) else: rd(d, h + 0x10, 4, big)
      let size = if wide: rd(d, h + 0x20, 8, big) else: rd(d, h + 0x14, 4, big)
      let align = if wide: rd(d, h + 0x30, 8, big) else: rd(d, h + 0x20, 4, big)
      r.readRecords(d, offset, size, big, noteAlign(align), nsElfSection)
    return true

  # No usable section headers: the PT_NOTE segments.
  if phoff == 0 or phnum == 0:
    return true
  if phentsize < minPh or phnum > uint64(d.len) div phentsize or
      not fits(d, phoff, phnum * phentsize):
    r.report(dkMalformedImage, phoff,
      "the program header table runs past the end of the file")
    return true
  for i in 0'u64 ..< phnum:
    let h = phoff + i * phentsize
    if rd(d, h, 4, big) != ptNote:
      continue
    let offset = if wide: rd(d, h + 8, 8, big) else: rd(d, h + 4, 4, big)
    let size = if wide: rd(d, h + 0x20, 8, big) else: rd(d, h + 0x10, 4, big)
    let align = if wide: rd(d, h + 0x30, 8, big) else: rd(d, h + 0x1C, 4, big)
    r.readRecords(d, offset, size, big, noteAlign(align), nsElfSegment)
  true

# ---------------------------------------------------------------------------
# Mach-O. Layout: <mach-o/loader.h> and <mach-o/fat.h> of Apple's cctools
# (https://github.com/apple-oss-distributions/cctools/blob/main/include/mach-o/loader.h).

const
  mhMagic = 0xFEEDFACE'u64
  mhMagic64 = 0xFEEDFACF'u64
  mhCigam = 0xCEFAEDFE'u64
  mhCigam64 = 0xCFFAEDFE'u64
  lcSegment = 0x1'u64
  lcSegment64 = 0x19'u64
  fatMagic = 0xCAFEBABE'u64
  fatMagic64 = 0xCAFEBABF'u64
  maxFatArches = 42'u64
    ## A larger slice count is read as "not a universal file": a Java class
    ## file shares the fat magic, and its next word, read as the count, is
    ## its version (major 45 for the oldest class files, then upwards; a
    ## non-zero minor version makes it far larger). LLVM's file-type
    ## detection draws the same line (``identify_magic`` in
    ## llvm/lib/BinaryFormat/Magic.cpp). No universal file holds 42 slices.
  zerofillTypes = [0x1'u64, 0xC, 0x12]
    ## S_ZEROFILL, S_GB_ZEROFILL, S_THREAD_LOCAL_ZEROFILL: no file data.

func isThinMachO(d: openArray[char]): bool =
  let m = rd(d, 0, 4, false)
  m in [mhMagic, mhMagic64, mhCigam, mhCigam64]

proc readMachO(r: var Reading; d: openArray[char]) =
  ## Reads a thin Mach-O image (``isThinMachO``).
  let m = rd(d, 0, 4, false)
  let big = m in [mhCigam, mhCigam64]
  let wide = m in [mhMagic64, mhCigam64]
  let hdr = if wide: 32'u64 else: 28'u64
  if not fits(d, 0, hdr):
    r.report(dkMalformedImage, 0, "the Mach-O header is cut off")
    return
  let ncmds = rd(d, 16, 4, big)
  let sizeofcmds = rd(d, 20, 4, big)
  var cmdsEnd = hdr + sizeofcmds
  if not fits(d, hdr, sizeofcmds):
    r.report(dkMalformedImage, hdr,
      "the load commands run past the end of the file")
    cmdsEnd = uint64(d.len)
  var at = hdr
  var i = 0'u64
  while i < ncmds and at + 8 <= cmdsEnd:
    let cmd = rd(d, at, 4, big)
    let cmdsize = rd(d, at + 4, 4, big)
    if cmdsize < 8 or cmdsize > cmdsEnd - at:
      r.report(dkMalformedImage, at, "load command " & $i &
        " has an impossible size " & $cmdsize)
      return
    if cmd == lcSegment or cmd == lcSegment64:
      let seg64 = cmd == lcSegment64
      let segHdr = if seg64: 72'u64 else: 56'u64
      let sectSize = if seg64: 80'u64 else: 68'u64
      let nsects = rd(d, at + (if seg64: 64'u64 else: 48'u64), 4, big)
      if cmdsize < segHdr or nsects > (cmdsize - segHdr) div sectSize:
        r.report(dkMalformedImage, at, "segment command " & $i &
          " lists more sections than it holds")
      else:
        for s in 0'u64 ..< nsects:
          let sh = at + segHdr + s * sectSize
          if fixedName(d, sh, 16) != machoSectionName or
              fixedName(d, sh + 16, 16) != machoSegmentName:
            continue
          let size = if seg64: rd(d, sh + 40, 8, big) else: rd(d, sh + 36, 4, big)
          let offset = rd(d, sh + (if seg64: 48'u64 else: 40'u64), 4, big)
          let flags = rd(d, sh + (if seg64: 64'u64 else: 56'u64), 4, big)
          if (flags and 0xFF) in zerofillTypes:
            continue
          r.readRecords(d, offset, size, big, 4, nsMachOSection)
    at += cmdsize
    inc i

proc readUniversal(r: var Reading; d: openArray[char]): bool =
  ## Reads a universal Mach-O file, each slice as a thin image; false when
  ## ``d`` is not one.
  let m = rd(d, 0, 4, true)
  if d.len < 8 or (m != fatMagic and m != fatMagic64):
    return false
  let nfat = rd(d, 4, 4, true)
  if nfat == 0 or nfat > maxFatArches:
    return false
  let wide = m == fatMagic64
  let entry = if wide: 32'u64 else: 20'u64
  if not fits(d, 8, nfat * entry):
    return false
  r.result.format = ifMachOUniversal
  for i in 0'u64 ..< nfat:
    let e = 8 + i * entry
    let cpu = uint32(rd(d, e, 4, true))
    let sub = uint32(rd(d, e + 4, 4, true))
    let offset = if wide: rd(d, e + 8, 8, true) else: rd(d, e + 8, 4, true)
    let size = if wide: rd(d, e + 16, 8, true) else: rd(d, e + 12, 4, true)
    if size == 0 or not fits(d, offset, size):
      r.report(dkMalformedImage, e, "slice " & $i &
        " lies outside the file")
      continue
    let docsBefore = r.result.documents.len
    var slice = MachOSlice(cpuType: cpu, cpuSubtype: sub,
      offset: int64(offset), size: int64(size))
    if not isThinMachO(d.toOpenArray(int(offset), int(offset + size) - 1)):
      r.report(dkMalformedImage, offset, "slice " & $i &
        " is not a Mach-O image")
    else:
      let savedBase = r.base
      r.base = savedBase + int64(offset)
      r.slice = int(i)
      r.readMachO(d.toOpenArray(int(offset), int(offset + size) - 1))
      r.base = savedBase
      r.slice = -1
    for k in docsBefore ..< r.result.documents.len:
      for id in r.result.documents[k].ids:
        if id notin slice.ids:
          slice.ids.add(id)
    slice.ids.sort()
    r.result.slices.add(slice)
  true

# ---------------------------------------------------------------------------
# PE. Layout: Microsoft's "PE Format"
# (https://learn.microsoft.com/en-us/windows/win32/debug/pe-format).

proc readPe(r: var Reading; d: openArray[char]): bool =
  ## Reads a PE image; false when ``d`` is not one.
  if d.len < 0x40 or not bytesEqual(d, 0, "MZ"):
    return false
  let pe = rd(d, 0x3C, 4, false)
  if not fits(d, pe, 24) or not bytesEqual(d, pe, "PE\0\0"):
    return false
  r.result.format = ifPe
  let coff = pe + 4
  let nsec = rd(d, coff + 2, 2, false)
  let optSize = rd(d, coff + 16, 2, false)
  let table = coff + 20 + optSize
  if not fits(d, table, nsec * 40):
    r.report(dkMalformedImage, table,
      "the section table runs past the end of the file")
    return true
  for i in 0'u64 ..< nsec:
    let h = table + i * 40
    if fixedName(d, h, 8) != peSectionName:
      continue
    let rawSize = rd(d, h + 16, 4, false)
    let rawPtr = rd(d, h + 20, 4, false)
    if rawSize > 0:
      r.readRecords(d, rawPtr, rawSize, false, 4, nsPeSection)
  true

# ---------------------------------------------------------------------------
# WebAssembly. Layout: the WebAssembly Core Specification, "Binary Format",
# "Modules" (https://webassembly.github.io/spec/core/binary/modules.html).

func leb32(d: openArray[char]; at: var uint64; limit: uint64;
           value: var uint64): bool =
  ## Decodes an unsigned LEB128 of at most 5 bytes (a ``u32``) at ``at``,
  ## not past ``limit``, and advances ``at``; false when it is cut off or
  ## longer.
  value = 0
  var shift = 0'u64
  for n in 0 ..< 5:
    if at >= limit or at >= uint64(d.len):
      return false
    let b = uint64(ord(d[int(at)]))
    inc at
    value = value or ((b and 0x7F) shl shift)
    if (b and 0x80) == 0:
      return value <= 0xFFFF_FFFF'u64
    shift += 7
  false

proc readWasm(r: var Reading; d: openArray[char]): bool =
  ## Reads a WebAssembly module; false when ``d`` is not one.
  if d.len < 8 or not bytesEqual(d, 0, "\0asm") or
      rd(d, 4, 4, false) != 1:
    return false
  r.result.format = ifWasm
  let fileEnd = uint64(d.len)
  var at = 8'u64
  while at < fileEnd:
    let sectionAt = at
    let id = uint64(ord(d[int(at)]))
    inc at
    var size = 0'u64
    if not leb32(d, at, fileEnd, size) or not fits(d, at, size):
      r.report(dkMalformedImage, sectionAt,
        "a section's size is cut off or runs past the end of the file")
      return true
    let payloadEnd = at + size
    if id == 0:
      var nameAt = at
      var nameLen = 0'u64
      if not leb32(d, nameAt, payloadEnd, nameLen) or
          nameLen > payloadEnd - nameAt:
        r.report(dkMalformedImage, sectionAt,
          "a custom section's name runs past the section")
      elif nameLen == uint64(wasmCustomSectionName.len) and
          bytesEqual(d, nameAt, wasmCustomSectionName):
        let records = nameAt + nameLen
        r.readRecords(d, records, payloadEnd - records, false, 4,
          nsWasmSection)
    at = payloadEnd
  true

# ---------------------------------------------------------------------------
# The scan.

func magicAt(d: openArray[char]; i: int): bool =
  if i < 0 or i > d.len - documentMagic.len:
    return false
  for k in 0 ..< documentMagic.len:
    if d[i + k] != documentMagic[k]:
      return false
  true

func headerAt(d: openArray[char]; i: int): bool =
  ## True when a header line, the magic, a major and an LF, starts at ``i``.
  ## Costs the length of the magic and the major only, whatever follows.
  if not magicAt(d, i):
    return false
  var k = i + documentMagic.len
  if k >= d.len or d[k] notin {'1'..'9'}:
    return false
  while k < d.len and d[k] in {'0'..'9'}:
    inc k
  k < d.len and d[k] == '\n'

proc scan(r: var Reading; d: openArray[char]; offset: uint64) =
  ## Finds every document in the bytes: an occurrence of the magic up to the
  ## first empty line after it. ``d`` lies at ``offset`` in the image (a
  ## stretch between two skipped descriptors), and only its own bytes are
  ## read: a document that would run past its end is not one.
  ##
  ## Linear in the size of the image, whatever it holds:
  ##
  ## * the next empty line is searched once, not once per occurrence;
  ## * an occurrence without a well-formed header line costs only the
  ##   header (``headerAt``), and the magic cannot overlap itself, so the
  ##   next occurrence starts after it;
  ## * an occurrence with a header is parsed, and ``parseDocument`` checks
  ##   control bytes and UTF-8 first, stopping at the first bad byte. Every
  ##   later occurrence before that byte ends at the same empty line, so it
  ##   holds the same bad byte and is skipped without being parsed.
  var i = 0
  var pair = 0          # a candidate for the first LF of the next LF LF
  while i <= d.len - documentMagic.len:
    if d[i] != documentMagic[0] or not magicAt(d, i):
      inc i
      continue
    if not headerAt(d, i):
      i += documentMagic.len   # not a document: skipped without a report
      continue
    if pair <= i:
      pair = i + 1
    while pair + 1 < d.len and not (d[pair] == '\n' and d[pair + 1] == '\n'):
      inc pair
    if pair + 1 >= d.len:
      break               # no empty line after this or any later occurrence
    let stop = pair + 2   # just past the empty line
    if stop - i > maxDocumentBytes:
      i += documentMagic.len
      continue
    let parsed = parseDocument(d.toOpenArray(i, stop - 1))
    if parsed.status == dsMalformed:
      # Not a document: skipped without a report, together with every
      # occurrence before the byte that made it malformed.
      var skip = documentMagic.len
      for p in parsed.problems:
        if p.kind in {dpControlByte, dpNotUtf8}:
          skip = max(skip, p.offset + 1)
      i += skip
      continue
    r.useDocument(d, offset + uint64(i), nsScan, parsed)
    i = stop

proc scanOutsideDescriptors(r: var Reading; d: openArray[char]) =
  ## Scans each stretch of ``d`` that no descriptor of ``r.descriptors``
  ## covers, on its own. Descriptors can overlap (a hostile image can name
  ## one region from several sections), so they are sorted and merged
  ## first. Every byte is still scanned at most once: the stretches are
  ## disjoint.
  var spans = r.descriptors
  spans.sort(proc (a, b: tuple[first, stop: uint64]): int =
    cmp(a.first, b.first))
  let fileEnd = uint64(d.len)
  var at = 0'u64          # the start of the stretch not yet scanned
  for s in spans:
    let first = min(s.first, fileEnd)
    if first > at:
      r.scan(d.toOpenArray(int(at), int(first) - 1), at)
    at = max(at, min(s.stop, fileEnd))
  if at < fileEnd:
    r.scan(d.toOpenArray(int(at), int(fileEnd) - 1), at)

# ---------------------------------------------------------------------------
# Entry points.

func readExecProtocolsFrom*(data: openArray[char]; image = "<memory>";
                            options = ReadOptions()): ExecProtocols =
  ## Reads the note of the image whose bytes are ``data``. ``image`` names
  ## it in diagnostics. See the module documentation.
  var r = Reading(options: options, slice: -1,
    walkBudget: 2'u64 * uint64(data.len),
    result: ExecProtocols(image: image, format: ifUnknown))
  if not r.readElf(data):
    if isThinMachO(data):
      r.result.format = ifMachO
      r.readMachO(data)
    elif not r.readUniversal(data):
      if not r.readPe(data):
        discard r.readWasm(data)
  if r.recordsSeen == 0 and not options.skipScan:
    r.scanOutsideDescriptors(data)
  for doc in r.result.documents:
    for id in doc.ids:
      if id notin r.result.ids:
        r.result.ids.add(id)
  r.result.ids.sort()
  r.result

proc readExecProtocols*(path: string; options = ReadOptions()):
    ExecProtocols {.raises: [IOError, OSError].} =
  ## Reads the note of the image at ``path`` without running it. Raises
  ## ``OSError`` or ``IOError`` when the file cannot be opened or mapped; an
  ## empty file declares nothing.
  var f: File
  if not open(f, path, fmRead):
    raise newException(IOError, "cannot open " & path)
  let size = getFileSize(f)
  close(f)
  if size == 0:
    return ExecProtocols(image: path, format: ifUnknown)
  var m = memfiles.open(path, mode = fmRead)
  try:
    result = readExecProtocolsFrom(
      toOpenArray(cast[ptr UncheckedArray[char]](m.mem), 0, m.size - 1),
      path, options)
  finally:
    m.close()

{.pop.}
