## ``tests`` declared not combinable, then combinable by another library:
## the compile stops at the second.

import ./sole_lib
import ./entries_lib

soleSuite("first"):
  discard
entry("tests")
