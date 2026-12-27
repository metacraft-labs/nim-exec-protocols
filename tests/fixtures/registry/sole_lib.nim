## A test framework whose test-only build owns the program's arguments, as
## a framework that answers from its own start-up code does: its tests
## entry cannot be combined with any other entry point. Every ``soleSuite``
## declares the entry (the same declaration again changes nothing), and the
## first one also adds ``test/2`` and writes the note when no owner claimed
## it.

import std/macros
import exec_protocols/registry

macro soleSuite*(name: untyped; body: untyped): untyped =
  ## A suite named ``name`` (a string literal); ``body`` runs as is.
  addProgramEntry("tests", "sole_lib's soleSuite (sole_lib)",
    combinable = false, name)
  addProgramProtocol("test/2", "sole_lib's soleSuite", name)
  result = newStmtList()
  if programNoteOwner() == "" and not noteWritten():
    result.add(programNote("sole_lib's soleSuite", programProtocols(), name))
  result.add(body)
