## A library that answers a protocol from its own start-up code, as a test
## framework does in a test-only program (it runs the tests when it is
## initialised, before the program's main code): when it is imported and no
## owner has claimed the note, it writes the note listing ``test/1`` and
## records that it answers at start-up. With an owner it writes nothing and
## leaves ``test/1`` to the owner.
##
## ``-d:startupLibAnswersAtStartup=false`` makes it write the note without
## saying so, as a copy of the registry from before ``answersAtStartup``
## does (the tests' negative control).

import std/macros
import exec_protocols/registry

const answersAtStartup {.booldefine: "startupLibAnswersAtStartup".} = true

macro writeStartupNote(at: untyped): untyped =
  if programNoteOwner() == "":
    addProgramProtocol("test/1", "startup_lib", at)
    result = programNote("startup_lib", programProtocols(), at,
      answersAtStartup = answersAtStartup)
  else:
    result = newStmtList()

writeStartupNote(here)
