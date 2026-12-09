## An entry that cannot be combined, alone, declared by two suites (the
## same declaration twice): the program compiles, with one entry and one
## note.

import ./sole_lib
import ./entries_lib

soleSuite("first"):
  discard
soleSuite("second"):
  discard

echo entriesText()
