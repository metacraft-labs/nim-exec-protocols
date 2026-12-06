## The library writes the note before the owner is imported; the owner adds
## no id of its own, so the note already written is the program's one note.

import ./contrib_lib

answer("complete-request/1")

import ./owner_lib

finish([])
