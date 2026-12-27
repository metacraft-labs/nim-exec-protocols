# nim-exec-protocols

A program can answer machine protocols beside its ordinary command line: it
can list and run its tests, answer a shell's completion request, or print its
command line or its configuration schema as data. A tool that wants to use
such a protocol has to know whether the program speaks it **before** it runs
the program, and it must not run the program to find out: the program may be
built for another machine, it may be slow, it may have side effects, or the
tool may not trust it.

The **Executable Protocol Note** is a short text the program carries in its
own file. It lists the ids of the protocols the program answers, one per
line. A tool reads it from the file without running the program, and a
person prints it with `readelf -n`, `strings` or a hex dump.

This Nim library writes the note into a program at compile time and reads it
from any program file, whatever language or toolchain built it. It depends on
nothing but the Nim compiler and its standard library.

## Quickstart

Declare the protocols a program answers, at the top level of any of its
modules:

```nim
import exec_protocols/[ids, writer]

embedExecProtocols([testProtocol, completeRequestProtocol])
```

Read them from a program file, without running it:

```nim
import exec_protocols

let found = readExecProtocols("path/to/program")
if found.answers(testProtocol):
  # run: path/to/program --exec-protocol=test/2 --out=<path> ...
  discard
for line in found.diagnosticLines:
  stderr.writeLine line   # malformed notes, named by file and offset
```

Install with `nimble install https://github.com/metacraft-labs/nim-exec-protocols`
or put its `src/` directory on the Nim path.

## The note

### The document

```
exec-protocols/1
test/2
complete-request/1

```

- UTF-8 text, LF line ends, no CR, no NUL, no comments.
- The first line is the header, `exec-protocols/<major>`.
- Each following line is one protocol id, `<name>/<major>`: the name matches
  `[a-z][a-z0-9-]*`, and the major is a decimal integer, at least 1, with no
  leading zeros.
- An empty line ends the document. A document with no id line says that the
  program answers no protocol.
- The document is at most 65536 bytes long.

A program that answers two majors of one protocol lists both ids, and a
caller uses the highest major it knows (`highestListedMajor`).

### The protocols

| id                    | what the program does                                                       |
| --------------------- | --------------------------------------------------------------------------- |
| `test/2`              | lists its tests and runs some or all of them, writing the results to a file |
| `complete-request/1`  | answers a shell's completion request for its command line                   |
| `completion-script/1` | prints a shell's completion script                                          |
| `help-json/1`         | prints its command line as a JSON document                                  |
| `config-schema/1`     | prints the JSON Schema of its configuration file                            |

`test/2` is the only test protocol. It is the earlier `test/1` with one
more result status, `xfail`, for a test declared expected to fail that
failed. This library does not know `test/1`, so a reader drops it like any
other id it does not know: a note that lists only `test/1` reads as
answering no test protocol.

Each id has constants in `exec_protocols/ids` (`testProtocol`,
`completeRequestProtocol`, ...). A caller can know ids of its own, such as
one describing a foreign test framework's flags: add them to
`ReadOptions.extraKnownIds`.

### Invoking a protocol

Every protocol is invoked in one form:

```
<program> --exec-protocol=<id> <protocol arguments...>
```

`--exec-protocol=<id>` is the first argument (`execProtocolArgument(id)`
builds it, `parseExecProtocolArgument` recognises it). Standard input is
empty and the working directory is the caller's choice. The answer is on
standard output, or in a file the caller names with an argument the protocol
defines (`test/2` uses `--out=<path>`); an answer file is written once, when
complete, by renaming a temporary file onto the path, so the path holds a
whole document or nothing.

Exit codes: 0, the program answered; 64 (`EX_USAGE` in `sysexits.h`), the
program does not answer that id, or the protocol's arguments are not ones it
defines; 70 (`EX_SOFTWARE`), the program could not produce its answer. A
protocol may define more. A signal, or a code the protocol does not define,
is a failure, never an answer.

### The record

In an image with sections, the document travels in a record with the layout
of an ELF note ([System V gABI, "Note Section"](https://refspecs.linuxfoundation.org/elf/gabi4+/ch5.pheader.html#note_section)),
the same bytes in every format:

| bytes    | content                                                               |
| -------- | --------------------------------------------------------------------- |
| 4        | `namesz` = 10                                                         |
| 4        | `descsz`: the descriptor's length, its NUL included, its padding not  |
| 4        | `type` = 1                                                            |
| 12       | the owner name `EXECPROTO`, a NUL, and 2 NULs of padding              |
| `descsz` | the descriptor: the document (ending with its empty line), then a NUL |
| 0 to 3   | NULs that pad the record to a multiple of 4 bytes                     |

The words are unsigned 32-bit integers in the image's byte order (ELF:
`EI_DATA`; Mach-O: as its magic shows; PE and WebAssembly: little-endian).
A record starts on a 4-byte boundary, and a section may hold several records
back to back.

| format                  | place                                                                                                    |
| ----------------------- | -------------------------------------------------------------------------------------------------------- |
| ELF                     | a section `.note.exec-protocols`, `SHT_NOTE`, flag `SHF_ALLOC` only, alignment 4, in a `PT_NOTE` segment |
| Mach-O                  | the section `__xproto` of the segment `__TEXT`, alignment 4                                              |
| PE                      | a section `.xproto` of initialized read-only data                                                        |
| WebAssembly             | a custom section `exec-protocols` holding one or more records                                            |
| text image (JavaScript) | the document alone, its bytes unchanged in the file                                                      |

`strip` keeps allocated ELF sections and Mach-O and PE sections, so the note
survives it; a tool that drops ELF section headers keeps the `PT_NOTE`
segment. An explicit section removal, a WebAssembly strip of custom
sections, or a packer that compresses the image removes or hides the note.

## Writing the note

`embedExecProtocols(ids)` formats the document at compile time (a malformed
id stops the compile) and emits code that places one record:

- **C, C++, Objective-C backends**: a constant in the section for the
  target's object format, chosen by the C compiler's predefined macros, so
  one build of the generated C serves every target. It is marked used, so
  neither the compiler nor the linker drops it. Under MSVC the constant has
  external linkage and a `/include` directive, which keeps it through
  `/OPT:REF`.
- **WebAssembly** (clang, emscripten): the record's bytes in the custom
  section, by a top-level assembler statement.
- **JavaScript backend**: the document as a template literal with real LF
  bytes, which a reader finds by its scan.

Several calls in one program, in one module or many, are legal; a reader
takes the union of their ids. A macro that computes its ids calls
`execProtocolNote(ids)` and returns its result, at a module's top level or
in a routine's body: the record is placed at the C file's scope either way.
In a routine it is part of the program only when the routine's code is
generated, so a routine the program never calls carries no record. `noteCSource(document,
symbol)` returns the C text itself, for a tool that generates C.

### One note per program

A program can have several libraries that answer protocols on its first
argument: a command-line library answers `complete-request/1`, a test
framework `test/2`, an entry-point library dispatches each protocol to the
code that answers it. Such libraries write the note through
`exec_protocols/registry`, so that the program carries one note, listing
each id once, whatever the order in which the program imports them:

- `addProgramProtocol(id, by)` adds an id the program answers;
  `programProtocols()` lists them, in the order added, each once.
- An **owner**, a library that controls a later point of the program where
  every id is known (an entry-point library's `main:` block), calls
  `claimNoteOwner(owner, module)` at the top level of its module, so the
  claim holds as soon as the module is imported, and at that later point
  returns `programNote(owner, ids)`, its own ids and `programProtocols()`.
- Any other library adds its ids, and writes the note itself
  (`programNote`) only when `programNoteOwner()` is empty. It then also refuses,
  with exit code 64, an `--exec-protocol=<id>` whose id the note does not
  list.

Each library also declares the entry points it puts in the program, and
whether each can be combined with other entry points in one executable:
`addProgramEntry(name, by, combinable)`, where `name` is the entry (`main`
for the program's own command line, `tests`, `complete`, ...) and `by`
names the declaring library and statement for messages. An entry-point
library's entries and a command-line library's `main` can be combined:
they answer from the program's main code, where the owner dispatches. An
entry that cannot be combined, such as a test framework that owns a
test-only program's arguments and answers from its own start-up code, or a
fuzzing target that replaces the program's `main`, must be the program's
only entry point:

- two combinable declarations of one name are one entry, whichever
  libraries made them, and the same declaration again (the same name, `by`
  and combinability) changes nothing, so a library passes the same `by` at
  every declaration and gives each statement's place in the optional
  `where` node;
- any other declaration stops the compile when it, or an entry already
  declared, cannot be combined: another name, the same name declared by
  another library, or the same name declared once combinable and once not.

The check runs at every declaration, so the compile stops at the second of
the two whichever comes first, with a message that names both entries, both
libraries and both places, and the entry that needs an executable of its
own. No library checks for another by name. `programEntries()` lists the
declarations. A library declares its entries before it adds its ids or
writes the note, so that a program combining entries that cannot be
combined stops at this check, with this message. Whether an entry can be
combined is not written into the note, which lists protocol ids only. So a program has one answerer: the
libraries whose entries can be combined answer from its main code, and a
library that answers from its start-up code is alone in its program.

The compiler reads a program's statements in order and runs nothing at the
end of a compile, so a library cannot wait for libraries imported after it.
When a library writes the note before the owner is imported, the note is
fixed: an owner that then writes the same ids writes nothing more (the note
in place is the program's note, and the owner answers), and an owner or
`addProgramProtocol` that would add another id stops the compile with a
message naming where the note was written and the fix, to import the
owner's module before it. A second note is never written. Two owners, a
note written twice by one writer, and a library that writes a note the
owner claimed also stop the compile.

The registry's state is kept in the compiler's `std/macrocache` under fixed
keys, so two copies of these modules in one program (a standard library
that vendors this package, and the package itself) share it. Each key ends
in a version that changes only with the meaning of what it holds, so two
copies of different revisions share every key both know. A copy from before
`addProgramEntry` shares the protocols and the note with a newer one but
declares no entry, so the combining check covers the libraries that declare
through a copy that has it. The readers (`programProtocols`,
`programNoteOwner`, `noteWritten`, `programEntries`) are templates and the
rest compile-time procedures, called from a macro or a `static:` block.

## Reading the note

`readExecProtocols(path)` maps the file (never runs, loads or links it) and:

1. **Sections.** Parses the format and collects every record with an
   accepted owner and type: in ELF (32 and 64 bits, either byte order) every
   note in every `SHT_NOTE` section, or in the `PT_NOTE` segments when there
   are no section headers; in Mach-O (thin, or universal per slice)
   `__TEXT,__xproto`; in PE `.xproto`; in WebAssembly every custom section
   `exec-protocols`. Zero bytes after the last record are padding.
2. **Scan.** Only when step 1 found no record of an accepted owner and
   type, valid or malformed, scans the bytes for `exec-protocols/` and
   reads from there to the first empty line. It skips the descriptor bytes
   of every well-formed note record step 1 walked, whatever its owner, so a
   note under another owner is not found by the scan either. An occurrence
   that does not give a valid document is skipped. This reads text images
   and programs whose toolchain cannot place a section.
3. **Merge.** The result's `ids` are the union of every valid document's
   known ids, sorted, each once. The order of the notes means nothing.

A record whose descriptor runs past its section or has no NUL, and a
document that is not valid UTF-8, holds a control byte other than LF, has no
valid header, does not end with an empty line, or is over the size limit,
are ignored and reported in `diagnostics` with their file offset; the rest
of the image is used. A document whose header names an unknown major is
ignored and reported. An id line that is not a protocol id is ignored and
reported; a well-formed id the reader does not know is ignored silently.
Every offset and length taken from the file is checked against its size,
and the work is linear in the file's size: the note sections are walked
for at most twice the file's bytes (a hostile image can name one region
from many section headers), and the scan looks at each byte a bounded
number of times.

`readExecProtocols(path, options)` takes a `ReadOptions`, whose zero value
is the ordinary reader; each field only adjusts it: `extraKnownIds` (ids the
caller knows besides this library's), `acceptUnknownIds` (keep every
well-formed id), `extraOwners` (owners and types accepted besides
`EXECPROTO` type 1) and `skipScan`.

A note can lie, and a program then answers wrongly or not at all; a caller
treats the answer as untrusted input and a missing answer as a failure. The
scan can also find a document the image only carries as data, so a
document's `source` says whether it came from a record or from the scan
(`foundByScan`). This library's own reader binaries hold the magic
`exec-protocols/` but no document, and are not read as declaring anything.

The accepted owners are `EXECPROTO` with type 1. The UAPI group's
[Package Metadata for Executable Files](https://uapi-group.org/specifications/specs/package_metadata_for_executable_files/)
uses the owner `FDO` for a note of the same pattern; if the group registers a
type for this record, add `AcceptedOwner(name: fdoOwner, noteType: <type>)` to
`ReadOptions.extraOwners`. The document does not change.

## API

| module                    | what it holds                                                                                                                                                             |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `exec_protocols`          | re-exports all of the below (the reader only off the JavaScript backend)                                                                                                  |
| `exec_protocols/ids`      | the id constants, `isProtocolId`, `protocolName`, `protocolMajor`, `highestListedMajor`, `execProtocolArgument`, `parseExecProtocolArgument`, `exitUsage`, `exitSoftware` |
| `exec_protocols/payload`  | `formatDocument`, `parseDocument`, `documentEnd`, `maxDocumentBytes`                                                                                                      |
| `exec_protocols/record`   | the owner, type and section names, `formatRecord`                                                                                                                         |
| `exec_protocols/writer`   | `embedExecProtocols`, `execProtocolNote`, `noteCSource`, `noteJsSource`                                                                                                   |
| `exec_protocols/registry` | `addProgramProtocol`, `programProtocols`, `claimNoteOwner`, `programNoteOwner`, `noteWritten`, `programNote`, `addProgramEntry`, `programEntries`, `ProgramEntry`         |
| `exec_protocols/reader`   | `readExecProtocols`, `readExecProtocolsFrom`, `ReadOptions`, `ExecProtocols`, `answers`, `foundByScan`, `diagnosticLines`                                                 |

## Contributing

See [AGENTS.md](AGENTS.md) for the build, test and lint commands and the
layout of the repository.

## License

Apache-2.0; see [LICENSE](LICENSE).
