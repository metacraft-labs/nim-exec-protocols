## A combinable entry declared through the package and one that cannot be
## combined declared through a copy of the registry, as when a standard
## library vendors this package: the copies share the declarations, so the
## compile stops at the second.

import ./entries_lib
import ./vendored_sole

entry("main")
vendoredSoleSuite("first"):
  discard
