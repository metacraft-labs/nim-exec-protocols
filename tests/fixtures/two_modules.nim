## A program whose note is written by two modules: this one and
## ``two_modules_other``. ``test/2`` is listed by both, so a reader must
## count it once.

import exec_protocols/[ids, writer]
import ./two_modules_other

embedExecProtocols([testProtocol, completeRequestProtocol])

echo otherModuleLoaded()
