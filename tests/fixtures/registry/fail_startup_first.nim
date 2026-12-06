## A library that answers at start-up writes the note, then the owner is
## imported: the owner's claim stops the compile, although the owner would
## write the same ids (the program would answer test/1 twice).

import ./startup_lib
import ./owner_lib

finish(["test/1"])
