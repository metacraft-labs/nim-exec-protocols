## The second module of ``two_modules``: it writes a note of its own.

import exec_protocols/[ids, writer]

embedExecProtocols(@[helpJsonProtocol, testProtocol])

proc otherModuleLoaded*(): bool = true
