## ``contrib_lib`` written against a copy of the registry (see
## ``vendored_program``). The test copies the package's modules to
## ``vendored/exec_protocols/`` beside this file, a package of its own.

import std/macros
import ./vendored/exec_protocols/registry

macro vendoredAnswer*(id: untyped): untyped =
  addProgramProtocol(id.strVal, "vendored_contrib's vendoredAnswer", id)
  if programNoteOwner() == "":
    result = programNote("vendored_contrib's vendoredAnswer",
      programProtocols(), id)
  else:
    result = newStmtList()
