## Two libraries declare the entry ``tests``, neither combinable: the
## compile stops at the second.

import ./sole_lib
import ./entries_lib

soleSuite("first"):
  discard
soleEntry("tests")
