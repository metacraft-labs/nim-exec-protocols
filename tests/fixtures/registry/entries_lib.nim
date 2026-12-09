## A library that declares entry points, as an entry-point library does:
## ``entry`` declares one that can be combined with others, ``soleEntry``
## one that cannot (an entry that replaces the program's ``main``, such as
## a fuzzing target). ``entriesText`` gives the program the declarations,
## so a test can read them from the program's output.

import std/macros
import exec_protocols/registry

macro entry*(name: untyped): untyped =
  ## Declares the entry ``name`` (a string literal), combinable.
  addProgramEntry(name.strVal, "entries_lib's entry (entries_lib)",
    combinable = true, name)
  result = newStmtList()

macro soleEntry*(name: untyped): untyped =
  ## Declares the entry ``name`` (a string literal), not combinable.
  addProgramEntry(name.strVal, "entries_lib's soleEntry (entries_lib)",
    combinable = false, name)
  result = newStmtList()

macro entriesText*(): untyped =
  ## The program's entry points as declared so far, one per line:
  ## ``<name> <combinable|alone> <by>``.
  var text = ""
  for e in programEntries():
    text.add(e.name & " " & (if e.combinable: "combinable" else: "alone") &
      " " & e.by & "\n")
  newLit(text)
