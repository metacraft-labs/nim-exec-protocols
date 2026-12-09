## A module with a suite of ``sole_lib``'s at its top level: importing it
## declares the tests entry, which cannot be combined.

import ./sole_lib

soleSuite("in a module"):
  discard
