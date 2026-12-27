## test_ids_and_payload: the protocol-id grammar, the invocation helpers, the
## document's format and its validation, and the record's bytes.
##
## These are checks of pure functions over strings; no image is involved,
## so nothing is built and nothing is mocked. Documents are assembled at run
## time (``docText``) so this binary holds no document of its own.

import std/[strutils, unittest]
import exec_protocols
import ./harness

suite "protocol ids":

  test "well-formed ids":
    for id in ["test/2", "complete-request/1", "a/1", "x9-/10",
               "gtest/123456789012345678901234567890"]:
      checkpoint id
      check isProtocolId(id)

  test "malformed ids":
    for id in ["", "test", "test/", "/1", "test/0", "test/01", "Test/1",
               "1test/1", "-test/1", "test/1/2", "te st/1", "test/1 ",
               "test/-1", "test/1a", "tést/1", "test\r/1", "test/+1"]:
      checkpoint id
      check not isProtocolId(id)

  test "name and major":
    check protocolName("complete-request/12") == "complete-request"
    check protocolMajor("complete-request/12") == "12"
    check protocolName("nope") == ""
    check protocolMajor("test/01") == ""
    check protocolId("test", 2) == "test/2"
    expect ValueError:
      discard protocolId("Test", 1)

  test "the known ids are well formed and distinct":
    var seen: seq[string] = @[]
    for id in knownProtocolIds:
      check isProtocolId(id)
      check id notin seen
      seen.add(id)
    check testProtocol in knownProtocolIds
    check completeRequestProtocol in knownProtocolIds

  test "a caller picks the highest major both sides know":
    let listed = @["sample/1", "sample/3", "other/2"]
    check highestListedMajor(listed, "sample", [1, 2]) == 1
    check highestListedMajor(listed, "sample", [1, 3]) == 3
    check highestListedMajor(listed, "sample", [2]) == 0
    check highestListedMajor(listed, "missing", [1, 2, 3]) == 0

  test "the invocation argument":
    check execProtocolArgument("test/2") == "--exec-protocol=test/2"
    expect ValueError:
      discard execProtocolArgument("test/01")
    var id = "untouched"
    check parseExecProtocolArgument("--exec-protocol=test/2", id)
    check id == "test/2"
    check parseExecProtocolArgument("--exec-protocol=", id)
    check id == ""
    id = "untouched"
    check not parseExecProtocolArgument("--exec-protocol", id)
    check not parseExecProtocolArgument("--exec-protocols=test/2", id)
    check not parseExecProtocolArgument("test/2", id)
    check id == "untouched"
    check exitUsage == 64 and exitSoftware == 70 and exitAnswered == 0

suite "formatting a document":

  test "the header, one id per line, the empty line":
    check formatDocument(["test/2", "help-json/1"]) ==
      docText("1", "test/2", "help-json/1")

  test "no ids: the header and the empty line":
    check formatDocument([]) == docText("1")

  test "a repeated id is written once":
    check formatDocument(["test/2", "help-json/1", "test/2"]) ==
      docText("1", "test/2", "help-json/1")

  test "a malformed id is refused":
    expect ValueError:
      discard formatDocument(["test/2", "Test/1"])
    expect ValueError:
      discard formatDocument(["test/2\nhelp-json/1"])

  test "a document over the size limit is refused":
    var ids: seq[string] = @[]
    var n = 0
    while ids.len * 12 < maxDocumentBytes + 100:
      ids.add("p" & align($n, 8, '0') & "/1")
      inc n
    expect ValueError:
      discard formatDocument(ids)

  test "every formatted document parses back":
    for ids in [@[], @["test/2"], @["complete-request/1", "config-schema/1",
                "completion-script/1"]]:
      let parsed = parseDocument(formatDocument(ids))
      check parsed.status == dsValid
      check parsed.ids == ids
      check parsed.problems.len == 0

suite "parsing a document":

  proc kindsOf(p: ParsedDocument): seq[DocumentProblemKind] =
    for x in p.problems:
      result.add(x.kind)

  test "a valid document":
    let p = parseDocument(docText("1", "test/2", "complete-request/1"))
    check p.status == dsValid
    check p.major == "1"
    check p.ids == @["test/2", "complete-request/1"]

  test "a repeated id counts once":
    let p = parseDocument(docText("1", "test/2", "test/2"))
    check p.ids == @["test/2"]

  test "an unknown id is kept by the parser (the reader filters it)":
    let p = parseDocument(docText("1", "test/9", "future-thing/1"))
    check p.status == dsValid
    check p.ids == @["test/9", "future-thing/1"]
    check p.problems.len == 0

  test "a malformed id line is ignored and reported, the rest used":
    let p = parseDocument(docText("1", "test/2", "Bad Line", "test/01",
      "help-json/1"))
    check p.status == dsValid
    check p.ids == @["test/2", "help-json/1"]
    check kindsOf(p) == @[dpBadIdLine, dpBadIdLine]
    check "Bad Line" in $p.problems[0]

  test "an unknown major is ignored and reported":
    let p = parseDocument(docText("2", "test/2"))
    check p.status == dsUnknownMajor
    check p.major == "2"
    check p.ids.len == 0
    check kindsOf(p) == @[dpUnknownMajor]

  test "a bad header":
    for header in ["0", "01", "", "x", "1 "]:
      checkpoint header
      let p = parseDocument(docText(header, "test/2"))
      check p.status == dsMalformed
      check kindsOf(p) == @[dpBadHeader]
    let other = parseDocument("not-the-magic/1\ntest/2\n\n")
    check kindsOf(other) == @[dpBadHeader]
    check kindsOf(parseDocument("\n\n")) == @[dpBadHeader]

  test "no empty line at the end":
    let full = docText("1", "test/2")
    let p = parseDocument(full[0 ..< ^1])
    check p.status == dsMalformed
    check kindsOf(p) == @[dpNoEmptyLine]
    check kindsOf(parseDocument("")) == @[dpNoEmptyLine]

  test "text after the empty line":
    let p = parseDocument(docText("1", "test/2") & "help-json/1\n")
    check kindsOf(p) == @[dpTextAfterEmptyLine]

  test "a control byte other than LF":
    for bad in ["\r", "\0", "\t", "\x7f", "\x01"]:
      let p = parseDocument(docText("1", "test/2" & bad))
      checkpoint escape(bad)
      check p.status == dsMalformed
      check kindsOf(p) == @[dpControlByte]
    # A CR before an LF (a CRLF document) is malformed, not tolerated. The
    # bytes are checked before the lines, so the CR is what is reported,
    # though such a document has no empty line either.
    let crlf = docText("1", "test/2").replace("\n", "\r\n")
    check kindsOf(parseDocument(crlf)) == @[dpControlByte]
    let crlfEnded = magicText() & "1\r\ntest/2\r\n\n"
    check kindsOf(parseDocument(crlfEnded)) == @[dpControlByte]

  test "invalid UTF-8":
    for bad in ["\xff", "\xc0\xaf", "\xe0\x80\xaf", "\xed\xa0\x80",
                "\xf4\x90\x80\x80", "\xc3", "\xe2\x82", "\x80"]:
      checkpoint escape(bad)
      let p = parseDocument(docText("1", "test/2", "x" & bad))
      check p.status == dsMalformed
      check kindsOf(p) == @[dpNotUtf8]

  test "valid UTF-8 on an id line is only a bad id line":
    let p = parseDocument(docText("1", "tést/1", "test/2"))
    check p.status == dsValid
    check p.ids == @["test/2"]
    check kindsOf(p) == @[dpBadIdLine]

  test "the size limit":
    var lines: seq[string] = @[]
    var size = docText("1").len
    var n = 0
    while true:
      let id = "p" & align($n, 8, '0') & "/1"
      if size + id.len + 1 > maxDocumentBytes:
        break
      lines.add(id)
      size += id.len + 1
      inc n
    let atLimit = docText("1", lines)
    check atLimit.len <= maxDocumentBytes
    check parseDocument(atLimit).status == dsValid
    lines.add("q" & repeat('x', maxDocumentBytes - atLimit.len) & "/1")
    let over = docText("1", lines)
    check over.len > maxDocumentBytes
    check kindsOf(parseDocument(over)) == @[dpTooLong]

  test "documentEnd finds the first empty line within the limit":
    let d = "junk" & docText("1", "test/2") & "more"
    let start = d.find(magicText())
    check documentEnd(d, start) == start + docText("1", "test/2").len
    check documentEnd("abc", 0) == -1
    check documentEnd("", 0) == -1
    let far = magicText() & "1\n" & repeat('a', maxDocumentBytes) & "\n\n"
    check documentEnd(far, 0) == -1

suite "the record":

  test "the layout, little-endian":
    let doc = docText("1", "test/2")
    let r = formatRecord(doc)
    check r.len mod 4 == 0
    check r[0 ..< 4] == "\x0a\0\0\0"                    # namesz 10
    check r[4 ..< 8] == char(doc.len + 1) & "\0\0\0"    # descsz, NUL included
    check r[8 ..< 12] == "\x01\0\0\0"                   # type 1
    check r[12 ..< 24] == "EXECPROTO\0\0\0"
    check r[24 ..< 24 + doc.len] == doc
    check r[24 + doc.len] == '\0'
    check r.len == 24 + padTo4(doc.len + 1)
    for c in r[24 + doc.len ..< r.len]:
      check c == '\0'

  test "the layout, big-endian":
    let doc = docText("1", "test/2", "help-json/1")
    let r = formatRecord(doc, bigEndian = true)
    check r[0 ..< 4] == "\0\0\0\x0a"
    check r[4 ..< 8] == "\0\0\0" & char(doc.len + 1)
    check r[8 ..< 12] == "\0\0\0\x01"

  test "padding for every remainder":
    for extra in 0 .. 3:
      let doc = docText("1", "t" & repeat('a', extra) & "/1")
      let r = formatRecord(doc)
      check r.len == 24 + padTo4(doc.len + 1)
      check r.len mod 4 == 0
