## ``tests`` declared combinable, then not combinable by another library:
## the compile stops at the second.

import ./sole_lib
import ./entries_lib

entry("tests")
soleSuite("first"):
  discard
