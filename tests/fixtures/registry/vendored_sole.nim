## ``sole_lib`` written against a copy of the registry (see
## ``vendored_sole_program``). The test copies the package's modules to
## ``vendored/exec_protocols/`` beside this file, a package of its own.

import std/macros
import ./vendored/exec_protocols/registry

macro vendoredSoleSuite*(name: untyped; body: untyped): untyped =
  addProgramEntry("tests", "vendored_sole's vendoredSoleSuite " &
    "(vendored_sole)", combinable = false, name)
  result = body
