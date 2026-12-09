## An entry that cannot be combined, declared from a template expanded
## twice and from a generic instantiated twice (each the same declaration
## again), beside a combinable entry in a ``when`` branch that is not
## compiled: the program compiles, with one entry.

import ./sole_lib
import ./entries_lib

template twice() =
  soleSuite("from a template"):
    discard

twice()
twice()

proc generic[T](x: T) =
  soleSuite("in a generic"):
    discard

generic(1)
generic("one")

when false:
  entry("main")

echo entriesText()
