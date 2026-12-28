## Helpers the tests share: where the repository and the toolchains are,
## running a tool with a deadline, compiling a Nim program with the compiler
## that runs the test, and building images for foreign targets with the
## cross toolchain (clang, the lld linkers, the LLVM binary tools).
##
## Nothing here mocks anything. Images are built by real compilers and
## linkers. A test that needs a tool that is not on hand fails with a
## message naming the variable that says where it is; the dev shell
## (``nix develop``) sets every one of them.
##
## Documents are built at run time (``docText``), never written as one
## string literal: a test binary that held a whole document as a constant
## would declare it to any reader's scan (the reader test reads its own
## binary to show that it does not).

import std/[monotimes, os, osproc, streams, strutils, times]
import exec_protocols

when defined(windows):
  import std/winlean
elif defined(posix):
  import std/posix
else:
  import std/posix

const
  testsDir* = currentSourcePath().parentDir()
  repoDir* = testsDir.parentDir()
  srcDir* = repoDir / "src"
  scratchRoot* = repoDir / ".nimcache" / "test-builds"
    ## Where builds go: inside the checkout, which ``.gitignore`` covers.

type RunResult* = object
  output*: string
    ## Standard output and standard error, interleaved.
  code*: int
  timedOut*: bool

const pipeChunk = 8192

proc remainingMs(deadline: MonoTime): int =
  let ms = inMilliseconds(deadline - getMonoTime())
  if ms <= 0: 0 else: int(ms)

proc appendBytes(output: var string; buf: openArray[char]; n: int) =
  if n <= 0:
    return
  let start = output.len
  output.setLen(start + n)
  copyMem(addr output[start], unsafeAddr buf[0], n)

when defined(posix):
  proc setNonBlocking(fd: FileHandle) =
    let flags = fcntl(cint(fd), F_GETFL, 0)
    if flags < 0:
      raiseOSError(osLastError())
    if fcntl(cint(fd), F_SETFL, flags or O_NONBLOCK) < 0:
      raiseOSError(osLastError())

proc drainOutput(p: Process; output: var string): bool =
  ## Reads every byte the pipe already holds. Returns true at end of file.
  var buf: array[pipeChunk, char]
  when defined(windows):
    while true:
      var avail: int32 = 0
      if not peekNamedPipe(p.outputHandle, lpTotalBytesAvail = addr avail):
        return true
      if avail <= 0:
        return false
      var nread: int32 = 0
      let toRead = min(avail, pipeChunk.int32)
      if readFile(p.outputHandle, addr buf[0], toRead, addr nread, nil) == 0:
        return true
      if nread <= 0:
        return true
      appendBytes(output, buf, nread)
  else:
    while true:
      let n = posix.read(cint(p.outputHandle), addr buf[0], buf.len)
      if n > 0:
        appendBytes(output, buf, int(n))
      elif n == 0:
        return true
      else:
        let err = errno
        if err == EINTR:
          continue
        if err == EAGAIN or err == EWOULDBLOCK:
          return false
        return true

proc waitForOutput(p: Process; timeoutMs: int) =
  ## Waits until the pipe has data, reaches end of file, or ``timeoutMs``
  ## passes. Does not start a thread.
  if timeoutMs <= 0:
    return
  when defined(windows):
    sleep(min(timeoutMs, 20))
  else:
    var pfd = TPollfd(fd: cint(p.outputHandle),
      events: POLLIN or POLLHUP or POLLERR)
    while true:
      let ready = poll(addr pfd, 1, cint(timeoutMs))
      if ready < 0 and errno == EINTR:
        continue
      break

proc reap(p: Process; limitMs: int) =
  let deadline = getMonoTime() + initDuration(milliseconds = limitMs)
  while p.running and getMonoTime() < deadline:
    sleep(min(remainingMs(deadline), 20))
  discard p.peekExitCode()

proc runTool*(exe: string; args: openArray[string];
              timeoutMs = 600_000): RunResult =
  ## Runs ``exe`` with ``args`` and kills it (by the pid this started, never
  ## by name) after ``timeoutMs``. The output is read while the tool runs: a
  ## pipe holds only a limited amount, and a tool that fills it would
  ## otherwise block until the deadline. The deadline covers the whole call,
  ## including a wait for end of file after the tool has ended, so a
  ## grandchild that keeps the pipe open cannot hold this past the limit.
  let p = startProcess(exe, args = @args,
    options = {poStdErrToStdOut, poUsePath})
  try:
    p.inputStream.close()
    when defined(posix):
      setNonBlocking(p.outputHandle)
    let deadline = getMonoTime() + initDuration(milliseconds = max(timeoutMs, 0))
    var eof = false
    var exitCode = -1
    while true:
      eof = drainOutput(p, result.output) or eof
      let peeked = p.peekExitCode()
      if peeked != -1:
        exitCode = peeked
      if exitCode != -1 and eof:
        break
      let left = remainingMs(deadline)
      if left <= 0:
        if p.running:
          result.timedOut = true
          try:
            p.kill()
          except OSError:
            discard
          reap(p, 5_000)
          discard drainOutput(p, result.output)
        else:
          discard drainOutput(p, result.output)
        break
      if eof:
        sleep(min(left, 20))
      else:
        waitForOutput(p, left)
    result.code = if result.timedOut: -1 else: exitCode
  finally:
    p.close()

proc mustRun*(exe: string; args: openArray[string];
              timeoutMs = 600_000): string =
  ## Runs a tool that must succeed; raises with its output when it does not.
  ## A run that hits the time limit says so, rather than reporting the kill.
  let r = runTool(exe, args, timeoutMs)
  if r.timedOut:
    raise newException(OSError, "`" & exe & " " & args.join(" ") &
      "` timed out after " & $timeoutMs & " ms:\n" & r.output)
  if r.code != 0:
    raise newException(OSError, "`" & exe & " " & args.join(" ") &
      "` failed (exit " & $r.code & "):\n" & r.output)
  r.output

proc toolFromEnv(variable, tool: string): string =
  ## ``$variable/tool`` (or ``$variable`` itself when ``tool`` is empty);
  ## raises when the variable is unset or the tool is not there.
  let base = getEnv(variable)
  if base.len == 0:
    raise newException(OSError, variable & " is not set: run the tests in " &
      "the dev shell (nix develop), which sets it, or point it at the " &
      "directory that holds " & (if tool.len > 0: tool else: "the tool"))
  result = if tool.len > 0: base / tool else: base
  if not fileExists(result):
    raise newException(OSError, result & " (from " & variable &
      ") does not exist")

proc clang*(): string = toolFromEnv("EXEC_PROTOCOLS_CLANG", "")
proc lld*(tool: string): string = toolFromEnv("EXEC_PROTOCOLS_LLD_BIN", tool)
proc llvm*(tool: string): string = toolFromEnv("EXEC_PROTOCOLS_LLVM_BIN", tool)

proc hostTool*(name: string): string =
  ## A tool from ``PATH`` (binutils' ``readelf``, ``strip``, ``objcopy``);
  ## raises when it is not there.
  result = findExe(name)
  if result.len == 0:
    raise newException(OSError, name & " is not on PATH: run the tests " &
      "in the dev shell (nix develop)")

proc buildDir*(name: string): string =
  ## A fresh directory for one build.
  result = scratchRoot / name
  removeDir(result)
  createDir(result)

# ---------------------------------------------------------------------------
# Documents, built at run time.

var magicHead = "exec-"
  ## A variable, so the compiler cannot fold ``docText``'s concatenations
  ## into a constant document in the test binary.

proc docText*(header: string; lines: varargs[string]): string =
  ## ``<header>\n<line>\n...\n\n`` where ``header`` is the part after the
  ## magic (``"1"`` gives ``exec-protocols/1``).
  result = magicHead & "protocols/" & header & "\n"
  for l in lines:
    result.add(l & "\n")
  result.add("\n")

proc magicText*(): string = magicHead & "protocols/"

# ---------------------------------------------------------------------------
# Nim programs.

proc compileNim*(source, name: string; backend = "c";
                 flags: openArray[string] = []): string =
  ## Compiles ``source`` with the Nim that runs this test, hermetically,
  ## into ``scratchRoot/name/name`` (``.js`` for the JavaScript backend),
  ## and returns that path. Raises with the compiler's output on failure.
  let dir = buildDir(name)
  result = dir / (if backend == "js": name & ".js" else: name)
  var args = @[backend, "--hints:off", "--warnings:off", "--skipParentCfg",
    "--skipUserCfg", "--path:" & srcDir, "--nimcache:" & (dir / "nimcache"),
    "-o:" & result]
  for f in flags:
    args.add(f)
  args.add(source)
  discard mustRun(getCurrentCompilerExe(), args)

proc compileNimFails*(source, name: string): RunResult =
  ## Compiles ``source`` expecting a failure; returns the compiler's run.
  let dir = buildDir(name)
  runTool(getCurrentCompilerExe(), ["c", "--hints:off", "--warnings:off",
    "--skipParentCfg", "--skipUserCfg", "--path:" & srcDir,
    "--nimcache:" & (dir / "nimcache"), "-o:" & (dir / name), source])

# ---------------------------------------------------------------------------
# Foreign images, from C units the writer (or a test) produces.

const entryC* = "void exec_protocols_test_entry(void) {}\n"
  ## The entry point every foreign image is linked with. Nothing runs it:
  ## the images are only read.

var symbolCount = 0

proc noteUnit*(ids: openArray[string]): string =
  ## The C unit the writer emits for a note listing ``ids``.
  inc symbolCount
  noteCSource(formatDocument(ids), "testNote" & $symbolCount)

type ObjectFormat* = enum
  ofElf, ofMachO, ofPe, ofWasm

proc rawUnit*(format: ObjectFormat; bytes: string): string =
  ## A C unit that places ``bytes`` (a whole number of 4-byte words, built
  ## with ``formatRecord`` or by hand) in the note section of ``format``, so
  ## a test can put records of any content, malformed ones included, into a
  ## real linked image.
  doAssert bytes.len mod 4 == 0
  inc symbolCount
  let symbol = "testRaw" & $symbolCount
  var arr = ""
  for i, c in bytes:
    if i > 0: arr.add(",")
    arr.add($ord(c))
  case format
  of ofElf:
    "__attribute__((section(\"" & elfSectionName & "\"), used, aligned(4))) " &
      "static const unsigned char " & symbol & "[] = {" & arr & "};\n"
  of ofMachO:
    "__attribute__((section(\"" & machoSegmentName & "," & machoSectionName &
      "\"), used, aligned(4))) static const unsigned char " & symbol &
      "[] = {" & arr & "};\n"
  of ofPe:
    "__attribute__((section(\"" & peSectionName & "\"), used, aligned(4))) " &
      "static const unsigned char " & symbol & "[] = {" & arr & "};\n"
  of ofWasm:
    var data = ""
    for c in bytes:
      data.add(".byte " & $ord(c) & "\\n")
    "__asm__(\".section \\\".custom_section." & wasmCustomSectionName &
      "\\\",\\\"\\\",@\\n" & data & ".text\\n\");\n"

proc compileUnits(dir, target: string; units: openArray[string];
                  cFiles: openArray[string] = [];
                  cFlags: openArray[string] = []): seq[string] =
  ## Compiles each unit (and each C file of ``cFiles``, with ``cFlags``) for
  ## ``target``, freestanding: the units include no header, and the C files
  ## only the compiler's own freestanding headers. Returns the object files.
  var sources: seq[string] = @[]
  for i, unit in units:
    let c = dir / ("unit" & $i & ".c")
    writeFile(c, (if i == 0: entryC else: "") & unit)
    sources.add(c)
  if units.len == 0:
    let c = dir / "entry.c"
    writeFile(c, entryC)
    sources.add(c)
  for f in cFiles:
    sources.add(f)
  for i, c in sources:
    let o = dir / ("object" & $i & ".o")
    var args = @["--target=" & target, "-ffreestanding", "-O2", "-c", c,
      "-o", o]
    for e in cFlags:
      args.add(e)
    discard mustRun(clang(), args)
    result.add(o)

proc buildElf*(name, target: string; units: openArray[string];
               cFiles: openArray[string] = [];
               cFlags: openArray[string] = []): string =
  ## An ELF executable for ``target`` (``x86_64-linux-gnu``,
  ## ``powerpc-linux-gnu``, ...) linked by ld.lld from ``units`` and
  ## ``cFiles``.
  let dir = buildDir(name)
  let objs = compileUnits(dir, target, units, cFiles, cFlags)
  result = dir / "image.elf"
  discard mustRun(lld("ld.lld"), @["-e", "exec_protocols_test_entry", "-o",
    result] & objs)

proc buildMachO*(name, arch: string; units: openArray[string];
                 cFiles: openArray[string] = [];
                 cFlags: openArray[string] = []): string =
  ## A Mach-O executable for ``arch`` (``x86_64``, ``arm64``) linked by
  ## ld64.lld from ``units`` and ``cFiles``.
  let dir = buildDir(name)
  let objs = compileUnits(dir, arch & "-apple-macos11", units, cFiles, cFlags)
  result = dir / "image.macho"
  discard mustRun(lld("ld64.lld"), @["-arch", arch, "-platform_version",
    "macos", "11.0", "11.0", "-e", "_exec_protocols_test_entry", "-dead_strip",
    "-o", result] & objs)

proc buildUniversal*(name: string; slices: openArray[string]): string =
  ## A universal Mach-O file of the thin images ``slices``, by llvm-lipo.
  let dir = buildDir(name)
  result = dir / "image.universal"
  discard mustRun(llvm("llvm-lipo"), @["-create"] & @slices & @["-output",
    result])

proc buildPe*(name, target: string; units: openArray[string];
              cFiles: openArray[string] = [];
              cFlags: openArray[string] = []): string =
  ## A PE executable for ``target`` (``x86_64-pc-windows-msvc``,
  ## ``x86_64-pc-windows-gnu``, ...) linked by lld-link from ``units``, with
  ## ``/OPT:REF`` so an unreferenced record that is not protected would be
  ## dropped.
  let dir = buildDir(name)
  let objs = compileUnits(dir, target, units, cFiles, cFlags)
  result = dir / "image.exe"
  discard mustRun(lld("lld-link"), @["/entry:exec_protocols_test_entry",
    "/subsystem:console", "/nodefaultlib", "/opt:ref", "/out:" & result] &
    objs)

proc buildWasm*(name: string; units: openArray[string];
                cFiles: openArray[string] = [];
                cFlags: openArray[string] = []): string =
  ## A WebAssembly module linked by wasm-ld from ``units`` and ``cFiles``.
  let dir = buildDir(name)
  let objs = compileUnits(dir, "wasm32-unknown-unknown", units, cFiles,
    cFlags)
  result = dir / "image.wasm"
  discard mustRun(lld("wasm-ld"), @["--no-entry",
    "--export=exec_protocols_test_entry", "-o", result] & objs)

proc sources*(p: ExecProtocols): seq[NoteSource] =
  ## Where each document was found, in order.
  for d in p.documents:
    result.add(d.source)

proc kinds*(p: ExecProtocols): seq[DiagnosticKind] =
  for d in p.diagnostics:
    result.add(d.kind)

proc withoutScan*(): ReadOptions =
  ReadOptions(skipScan: true)
