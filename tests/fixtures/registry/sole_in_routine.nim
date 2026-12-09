## The program's first suite of ``sole_lib``'s is in a procedure's body,
## so the note's statement expands there; a second suite is at the top
## level. The program compiles, and its one note, written from the
## procedure, is read back from the binary. With ``-d:neverCalled`` the
## procedure is never called, so its code, the note's record with it, is
## not generated: the program carries no note.

import ./sole_lib
import ./entries_lib

proc firstSuites() =
  soleSuite("in a procedure"):
    discard

when not defined(neverCalled):
  firstSuites()

soleSuite("at the top level"):
  discard

echo entriesText()
