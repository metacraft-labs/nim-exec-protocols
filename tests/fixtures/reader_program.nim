## A small tool built on the reader: prints the protocols of each image
## named on its command line. Its own binary holds the magic (the reader's
## constant), so a reader must not take it for a note.

import std/os
import exec_protocols/reader

for i in 1 .. paramCount():
  let p = readExecProtocols(paramStr(i))
  echo paramStr(i), ": ", p.ids
  for line in p.diagnosticLines:
    echo line
