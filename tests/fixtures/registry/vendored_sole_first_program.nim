## The order of ``vendored_sole_program`` reversed: the entry that cannot
## be combined is declared through a copy of the registry first, then a
## combinable entry through the package. The copies share the
## declarations, so the compile stops at the second.

import ./entries_lib
import ./vendored_sole

vendoredSoleSuite("first"):
  discard
entry("main")
