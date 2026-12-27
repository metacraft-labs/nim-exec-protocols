## A module whose suite declares the tests entry, then the program's
## command line: the compile stops at the command line.

import ./sole_module
import ./cmdline_lib

ownCommandLine("prog")
