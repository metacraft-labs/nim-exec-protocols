## The library writes the note before the owner is imported, and the owner
## would add an id: the compile stops and names the fix.

import ./contrib_lib

answer("complete-request/1")

import ./owner_lib

finish(["test/1"])
