## The program's command line, then a module whose suite declares the
## tests entry: the compile stops in that module.

import ./cmdline_lib

ownCommandLine("prog")

import ./sole_module
