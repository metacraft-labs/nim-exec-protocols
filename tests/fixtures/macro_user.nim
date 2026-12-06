## A program whose note is written by a macro of its own that computes the
## ids, the way a library that knows which entries a program holds calls
## ``execProtocolNote``.

import exec_protocols/[ids, writer]

macro declareProtocols(withSchema: static bool): untyped =
  var listed = @[testProtocol]
  if withSchema:
    listed.add(configSchemaProtocol)
  execProtocolNote(listed)

declareProtocols(true)
