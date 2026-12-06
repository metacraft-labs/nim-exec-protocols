## A library that answers a protocol itself, as a command-line library
## answers completion requests: it adds the id to the program's ids and,
## when no owner has claimed the note, writes the note itself.

import std/macros
import exec_protocols/registry

macro answer*(id: untyped): untyped =
  ## Answers the protocol ``id`` (a string literal).
  addProgramProtocol(id.strVal, "contrib_lib's answer", id)
  if programNoteOwner() == "":
    result = programNote("contrib_lib's answer", programProtocols(), id)
  else:
    result = newStmtList()

macro writeAnyway*(id: untyped): untyped =
  ## Writes a note listing ``id`` without asking whether an owner claimed
  ## it: the mistake the registry refuses.
  programNote("contrib_lib's writeAnyway", [id.strVal], id)
