## The owner is imported before the library that answers at start-up: the
## library writes nothing, and the owner's note lists test/1.

import ./owner_lib
import ./startup_lib

finish(["test/1"])
