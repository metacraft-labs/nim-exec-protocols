## A child the ``runTool`` tests start. Each command is one behaviour the
## helper must handle: a quiet success, a failure that writes to stderr, a
## given exit code, a POSIX signal, a sleep, a write larger than a pipe, a
## write then a sleep, and a grandchild that keeps stdout open after this
## process has ended.
##
## The commands are arguments, not environment, so a test names what it
## runs. Nothing here is mocked.

import std/[os, osproc, strutils]

when defined(posix):
  import std/posix

proc exitNow(code: int) {.noreturn.} =
  ## ``quit`` saturates a POSIX status to ``int8``, so 137 would become 127.
  ## ``exit`` keeps the status the tests ask for.
  when defined(posix):
    proc c_exit(code: cint) {.importc: "exit", header: "<stdlib.h>", noreturn.}
    c_exit(code.cint)
  else:
    quit(code)

proc writePid(path: string) =
  writeFile(path, $getCurrentProcessId())

proc hold(ms: int) =
  sleep(ms)

let args = commandLineParams()
if args.len == 0:
  quit(2)

case args[0]
of "ok":
  stdout.write("ok\n")
  quit(0)
of "fail":
  stderr.write("boom\n")
  quit(3)
of "exit":
  if args.len < 2: quit(2)
  exitNow(parseInt(args[1]))
of "signal":
  when defined(posix):
    discard posix.kill(Pid(getCurrentProcessId()), SIGTERM)
    hold(5_000)
    quit(1)
  else:
    quit(2)
of "sleep":
  if args.len < 2: quit(2)
  hold(parseInt(args[1]))
  quit(0)
of "write":
  if args.len < 2: quit(2)
  let n = parseInt(args[1])
  stdout.write(repeat('x', n))
  stdout.flushFile()
  quit(0)
of "both":
  stdout.write("OUT\n")
  stdout.flushFile()
  stderr.write("ERR\n")
  stderr.flushFile()
  quit(0)
of "partial-sleep":
  if args.len < 2: quit(2)
  stdout.write("partial\n")
  stdout.flushFile()
  hold(parseInt(args[1]))
  quit(0)
of "pid-sleep":
  if args.len < 3: quit(2)
  writePid(args[1])
  hold(parseInt(args[2]))
  quit(0)
of "grandchild":
  ## Starts a sleeper that inherits this process's stdout (the pipe
  ## ``runTool`` holds), writes the sleeper's pid, and exits. The sleeper
  ## keeps the pipe open after this process has ended.
  if args.len < 3: quit(2)
  let child = startProcess(getAppFilename(), args = ["sleep", args[1]],
    options = {poParentStreams})
  writePid(args[2])
  quit(0)
else:
  quit(2)
