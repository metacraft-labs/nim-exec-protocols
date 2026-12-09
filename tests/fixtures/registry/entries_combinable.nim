## Entries that can be combined: two names, and ``main`` declared by two
## libraries, which is one entry. The program compiles and prints its
## entries.

import ./entries_lib
import ./cmdline_lib

ownCommandLine("prog")
entry("main")
entry("complete")
ownCommandLine("prog")

echo entriesText()
