## exec_protocols: the Executable Protocol Note.
##
## A program can answer machine protocols beside its ordinary command line:
## list and run its tests, answer a shell's completion request, print its
## command line or its configuration schema as data. A tool that wants to use
## such a protocol must know whether the program speaks it before it runs the
## program, and must not run the program to find out: the program may be
## built for another machine, it may be slow, it may have side effects, or the
## tool may not trust it.
##
## The note is a short text the program carries in its own file: the ids of
## the protocols it answers, one per line. This package writes it
## (``exec_protocols/writer``) and reads it (``exec_protocols/reader``):
##
## * ``exec_protocols/ids``: the protocol ids, their grammar and the
##   invocation form ``<program> --exec-protocol=<id> ...``.
## * ``exec_protocols/payload``: the document, formatted and parsed.
## * ``exec_protocols/record``: the record that carries the document, and
##   where each object format places it.
## * ``exec_protocols/writer``: ``embedExecProtocols``, which embeds the
##   note in the program being compiled.
## * ``exec_protocols/registry``: the program's one note, shared by the
##   libraries that answer protocols on its first argument
##   (``addProgramProtocol``, ``claimNoteOwner``, ``programNote``), and the
##   program's entry points, each stating whether it can be combined with
##   others in one executable (``addProgramEntry``).
## * ``exec_protocols/reader``: ``readExecProtocols``, which reads a
##   program's note from its file (ELF, Mach-O, PE, WebAssembly, text).
##
## This module re-exports all six. The reader maps files, which the
## JavaScript backend cannot do, so on that backend it is left out; a
## program compiled to JavaScript can still embed its note.
##
## Imports: the six modules above, nothing else.

import exec_protocols/[ids, payload, record, writer, registry]
export ids, payload, record, writer, registry

when not defined(js):
  import exec_protocols/reader
  export reader
