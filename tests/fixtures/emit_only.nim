## A module that does nothing but write a note. Its generated C needs no
## other module, so a test can compile it alone for a foreign target with
## the cross toolchain (see test_writer_nim_programs).

{.used.}  # imported only for its note, never for a symbol

import exec_protocols/[ids, writer]

embedExecProtocols([testProtocol, helpJsonProtocol])
