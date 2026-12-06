## An owner of the program's note, as nim-entrypoints is: it claims the
## note when it is imported, and writes it in ``finish``, at a point of the
## program it controls, listing ids of its own and the program's.

import std/macros
import exec_protocols/registry

static:
  claimNoteOwner("owner_lib", "owner_lib")

macro finish*(own: untyped): untyped =
  ## Writes the note: the ids in the array literal ``own``, then the
  ## program's.
  var ids: seq[string] = @[]
  for n in own:
    ids.add(n.strVal)
  for id in programProtocols():
    if id notin ids:
      ids.add(id)
  programNote("owner_lib", ids, own)
