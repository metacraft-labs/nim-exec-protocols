## Two copies of the registry in one program: a library that answers at
## start-up writes the note through a copy, then the owner, which uses the
## package, is imported. They share one registry, so the owner's claim
## stops the compile as it does with one copy.

import ./vendored_startup
import ./owner_lib

finish(["test/1"])
