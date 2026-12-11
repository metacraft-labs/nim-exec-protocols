## Two copies of the registry in one program, as when a standard library
## vendors this package and the package is also on the path: the owner uses
## the package, ``vendored_contrib`` a copy the test makes under
## ``vendored/``. They still share one registry, so one note lists both ids.

import ./owner_lib
import ./vendored_contrib

vendoredAnswer("complete-request/1")
finish(["test/2"])
