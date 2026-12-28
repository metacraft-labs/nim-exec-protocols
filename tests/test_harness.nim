## test_harness: ``runTool`` and ``mustRun`` of ``tests/harness.nim``.
##
## ``runTool`` starts a real child (the fixture ``tests/fixtures/run_tool_child.nim``,
## built with the compiler that runs this test) and must collect every byte
## the child writes, honour a deadline of a second or two, kill only the pid
## it started, and keep the output written so far when the deadline hits.
## ``mustRun`` must say when that deadline was the reason it stopped.
##
## Nothing is mocked. Limits are a second or two, never minutes. Directories
## are the per-build ones under ``.nimcache/test-builds``. A leftover
## grandchild is killed by the pid the fixture wrote, never by name.
##
## Windows has no POSIX signals, so the signal case is skipped there with
## that reason. The file-descriptor and thread counts are read from
## ``/proc`` on Linux and ``/dev/fd`` on macOS; on Windows those counts are
## skipped with that reason.

import std/[os, osproc, strutils, times, unittest]
import ./harness

when defined(posix):
  import std/posix
elif defined(windows):
  import std/winlean

const
  fixtures = testsDir / "fixtures"
  shortLimitMs = 1_500
  slackSec = 3.0

proc elapsedSec(start: float): float =
  epochTime() - start

proc pidAlive(pid: int): bool =
  if pid <= 0:
    return false
  when defined(posix):
    result = posix.kill(Pid(pid), 0) == 0
  elif defined(windows):
    const processQueryLimitedInformation = 0x1000
    const stillActive = 259
    let handle = openProcess(processQueryLimitedInformation, 0, pid.int32)
    if handle == 0:
      return false
    var code: int32
    discard getExitCodeProcess(handle, code)
    discard closeHandle(handle)
    result = code == stillActive
  else:
    result = false

proc killPid(pid: int) =
  ## Ends ``pid`` if it is still running. The pid is one this test (or the
  ## child it started) obtained, never a name.
  if pid <= 0 or not pidAlive(pid):
    return
  when defined(posix):
    discard posix.kill(Pid(pid), SIGKILL)
    var status: cint
    discard waitpid(Pid(pid), status, WNOHANG)
  elif defined(windows):
    let killer = startProcess("taskkill", args = ["/PID", $pid, "/F"],
      options = {poUsePath, poStdErrToStdOut, poDaemon})
    discard killer.waitForExit(5_000)
    killer.close()

proc readPid(path: string): int =
  parseInt(readFile(path).strip())

proc countOpenFds(): int =
  when defined(linux):
    for _ in walkDir("/proc/self/fd"):
      inc result
  elif defined(macosx):
    for _ in walkDir("/dev/fd"):
      inc result
  else:
    result = -1

proc countThreads(): int =
  when defined(linux):
    for _ in walkDir("/proc/self/task"):
      inc result
  else:
    result = -1

suite "runTool and mustRun":

  let helper = compileNim(fixtures / "run_tool_child.nim", "run_tool_child")

  test "a quiet success returns the output and exit 0":
    let r = runTool(helper, ["ok"], timeoutMs = shortLimitMs)
    check r.output == "ok\n"
    check r.code == 0
    check not r.timedOut

  test "stdout and stderr are interleaved in one string":
    let r = runTool(helper, ["both"], timeoutMs = shortLimitMs)
    check "OUT" in r.output
    check "ERR" in r.output
    check r.code == 0
    check not r.timedOut

  test "a non-zero exit is returned with the tool's output":
    let r = runTool(helper, ["fail"], timeoutMs = shortLimitMs)
    check "boom" in r.output
    check r.code == 3
    check not r.timedOut

  test "mustRun returns the output of a tool that succeeds":
    check mustRun(helper, ["ok"], timeoutMs = shortLimitMs) == "ok\n"

  test "mustRun raises with the tool's output when it fails":
    var raised = false
    try:
      discard mustRun(helper, ["fail"], timeoutMs = shortLimitMs)
    except OSError as e:
      raised = true
      check "boom" in e.msg
      check "exit 3" in e.msg
    check raised

  test "output larger than a pipe is read in full while the tool runs":
    const nbytes = 200_000
    let start = epochTime()
    let r = runTool(helper, ["write", $nbytes], timeoutMs = shortLimitMs)
    check elapsedSec(start) < slackSec
    check r.output.len == nbytes
    if r.output.len == nbytes:
      check r.output == repeat('x', nbytes)
    check r.code == 0
    check not r.timedOut

  test "at the limit the tool is killed, timedOut is true, code is -1":
    let dir = buildDir("runtool-timeout")
    let pidFile = dir / "child.pid"
    let start = epochTime()
    let r = runTool(helper, ["pid-sleep", pidFile, "30000"],
      timeoutMs = shortLimitMs)
    check elapsedSec(start) < slackSec
    check fileExists(pidFile)
    check r.timedOut
    check r.code == -1
    let pid = readPid(pidFile)
    check pid > 0
    check not pidAlive(pid)

  test "output written before the limit is kept":
    let start = epochTime()
    let r = runTool(helper, ["partial-sleep", "30000"],
      timeoutMs = shortLimitMs)
    check elapsedSec(start) < slackSec
    check r.timedOut
    check r.code == -1
    check "partial" in r.output

  test "mustRun says when the time limit was the reason":
    var raised = false
    try:
      discard mustRun(helper, ["sleep", "30000"], timeoutMs = shortLimitMs)
    except OSError as e:
      raised = true
      check "timed out" in e.msg
    check raised

  test "a tool that exits 137 by itself is not reported as timed out":
    let r = runTool(helper, ["exit", "137"], timeoutMs = shortLimitMs)
    check r.code == 137
    check not r.timedOut

  test "a tool that ends by a signal is not reported as timed out":
    when defined(posix):
      let r = runTool(helper, ["signal"], timeoutMs = shortLimitMs)
      check r.code == 128 + SIGTERM
      check not r.timedOut
    else:
      skip()
      checkpoint "Windows has no POSIX signals; a signal death cannot be produced"

  test "killing at the limit uses the pid started, not the executable name":
    let sibling = startProcess(helper, args = ["sleep", "30000"],
      options = {poUsePath})
    try:
      let r = runTool(helper, ["sleep", "30000"], timeoutMs = shortLimitMs)
      check r.timedOut
      check r.code == -1
      check sibling.running
    finally:
      if sibling.running:
        sibling.kill()
      discard sibling.waitForExit(5_000)
      sibling.close()

  test "a grandchild that keeps the pipe open does not outwait the limit":
    let dir = buildDir("runtool-grandchild")
    let pidFile = dir / "grandchild.pid"
    var grandchild = 0
    try:
      let start = epochTime()
      let r = runTool(helper, ["grandchild", "8000", pidFile],
        timeoutMs = shortLimitMs)
      check elapsedSec(start) < slackSec
      check fileExists(pidFile)
      grandchild = readPid(pidFile)
      check grandchild > 0
      check not r.timedOut
      check r.code == 0
    finally:
      killPid(grandchild)

  test "runTool leaves no extra file descriptor or thread behind":
    when defined(linux) or defined(macosx):
      let fdsBefore = countOpenFds()
      let threadsBefore = countThreads()
      for _ in 0 ..< 8:
        let r = runTool(helper, ["ok"], timeoutMs = shortLimitMs)
        check r.code == 0
      check countOpenFds() <= fdsBefore
      when defined(linux):
        check countThreads() <= threadsBefore
    else:
      skip()
      checkpoint "Windows does not expose /proc/self/fd or /dev/fd"
