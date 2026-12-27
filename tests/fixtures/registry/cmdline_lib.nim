## A command-line library: the program's own command line is the entry
## ``main``, which can be combined with other entries.

import std/macros
import exec_protocols/registry

macro ownCommandLine*(program: untyped): untyped =
  ## Declares the program's command line (``program``, a string literal,
  ## names it).
  addProgramEntry("main", "cmdline_lib's ownCommandLine (cmdline_lib)",
    combinable = true, program)
  result = newStmtList()
