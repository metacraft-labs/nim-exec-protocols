## ``startup_lib`` written against a copy of the registry (see
## ``vendored_startup_program``). The test copies the package's modules to
## ``vendored/exec_protocols/`` beside this file, a package of its own.

import std/macros
import ./vendored/exec_protocols/registry

macro writeVendoredStartupNote(at: untyped): untyped =
  if programNoteOwner() == "":
    addProgramProtocol("test/1", "vendored_startup", at)
    result = programNote("vendored_startup", programProtocols(), at,
      answersAtStartup = true)
  else:
    result = newStmtList()

writeVendoredStartupNote(here)
