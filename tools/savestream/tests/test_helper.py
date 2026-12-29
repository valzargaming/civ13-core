"""Offline tests for the 64-bit stream save helper (tools/savestream).

They compile the helper with the host compiler and drive it over the same
pipe protocol the call_ext shim uses. No BYOND install is needed.

    python3 -m unittest tools/savestream/tests/test_helper.py
"""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from helper_client import (  # noqa: E402
    Helper,
    Path_,
    Raw,
    build_helper,
    find_c_compiler,
    parse_token,
    record,
    subtree,
    tok_str,
)

ICON_TEXT = (
    'filedata("name=t.dmi;length=4;crc32=0x0;encoding=base64",{"\n'
    'AAECAw==\n"})'
)


@unittest.skipUnless(find_c_compiler(), "C compiler required to build savestream_helper")
class HelperTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory(prefix="savestream-test-")
        cls.addClassCleanup(folder.cleanup)
        cls.tmp = Path(folder.name)
        cls.exe = build_helper(cls.tmp)

    def write(self, name: str, batches: list[str], force: bool = False) -> tuple[Path, dict]:
        out = self.tmp / name
        h = Helper(self.exe, "write", out)
        for batch in batches:
            self.assertEqual(h.request("W", batch), b"OK")
        summary = json.loads(h.request("F", "force" if force else ""))
        h.close()
        return out, summary

    def test_round_trip_values(self):
        values = {
            "/format_version": 3,
            "/generation": "round-v2:abc",
            "/entries/0/1/type": Path_("/turf/floor/grass"),
            "/entries/0/1/name": {"kind": "value", "value": 'he said "hi"\nnew ü'},
            "/entries/0/1/n": {"kind": "value", "value": 1.12345684},
            "/entries/0/1/neg": -0.5,
            "/entries/0/1/content": ["1;2;3", "4"],
            "/entries/0/1/nested": [None, Path_("/datum"), {"x": []}],
            "/map/1/1/1": 1,
        }
        records = [record(p, v) for p, v in values.items()]
        # Records may arrive across several batches.
        out, summary = self.write("values.stream", ["".join(records[:4]), "".join(records[4:])])
        self.assertTrue(summary["valid"], summary)
        self.assertTrue(summary["published"])
        self.assertEqual(summary["nodes"], len(values))
        r = Helper(self.exe, "read", out)
        try:
            v, _ = parse_token(r.request("G", "/entries/0/1/name"))
            self.assertEqual(v, [("kind", "value"), ("value", 'he said "hi"\nnew ü')])
            v, _ = parse_token(r.request("G", "/entries/0/1/n"))
            self.assertAlmostEqual(v[1][1], 1.12345684, places=7)
            v, _ = parse_token(r.request("G", "/entries/0/1/type"))
            self.assertEqual(v.path, "/turf/floor/grass")
            self.assertEqual(r.request("G", "/missing"), b"?")
            names, _ = parse_token(r.request("D", "/entries/0/1"))
            self.assertEqual(sorted(n[0] for n in names), ["content", "n", "name", "neg", "nested", "type"])
            names, _ = parse_token(r.request("D", "/"))
            self.assertEqual(sorted(n[0] for n in names), ["entries", "format_version", "generation", "map"])
            v, _ = parse_token(r.request("G", "/entries/0/1/nested"))
            self.assertIsNone(v[0][0])
            self.assertEqual(v[1][0].path, "/datum")
        finally:
            r.close()

    def test_text_request_renders_savefile_text(self):
        batch = record("/entries/0/1/type", Path_("/obj/item"))
        batch += record("/entries/0/1/name", 'q"uo\\te [b] {"x"}\nnl\ttab é')
        batch += record("/entries/0/1/items", {"a": [1.5, -2, None], "b": Path_("/datum")})
        batch += record("/entries/0/1/icon", {"kind": "value", "value": Raw(ICON_TEXT)})
        batch += record("/entries/0/1/far", float("inf"))
        batch += record("/entries/0/1/odd-name", 7)
        batch += record("/entries/0/1/sub/deep", 8)
        batch += record("/entries/0/2/type", Path_("/obj"))
        batch += record("/entries/1/513/type", Path_("/obj"))
        for i in (1, 2, 10, 513):
            batch += record(f"/lists/{i}", {"kind": "scalars", "length": i})
        batch += record("/lists/2/1/key", "k")
        raw = batch.encode() + tok_str("W", "/entries/0/2/name").encode() + b"S3:\xff\x01x"
        out = self.tmp / "text.stream"
        h = Helper(self.exe, "write", out)
        self.assertEqual(h.request("W", raw), b"OK")
        self.assertTrue(json.loads(h.request("F", "force"))["published"])
        h.close()
        r = Helper(self.exe, "read", out)
        try:
            reply = r.request("T", "/entries/0")
            count, rest = reply.split(b";", 1)
            # inf, a text macro and a name with no savefile text form come back by path.
            self.assertEqual(int(count), 3)
            missing = []
            for _ in range(int(count)):
                head, rest = rest[1:].split(b":", 1)
                missing.append(rest[:int(head)].decode())
                rest = rest[int(head):]
            self.assertEqual(sorted(missing), ["/entries/0/1/far", "/entries/0/1/odd-name", "/entries/0/2/name"])
            text = rest.decode()
            self.assertEqual(text.splitlines()[0], "1")
            self.assertIn('\tname = "q\\"uo\\\\te \\[b\\] {\\"x\\"}\\nnl\ttab é"\n', text)
            self.assertIn('\titems = list("a" = list(1.5,-2,null),"b" = /datum)\n', text)
            self.assertIn('\ticon = list("kind" = "value","value" = filedata("name=t.dmi;length=4;crc32=0x0;encoding=base64",{"\nAAECAw==\n"}))\n', text)
            self.assertIn("\tsub\n\t\tdeep = 8\n", text)
            # A handed-back node keeps its name line; the game writes its value.
            self.assertIn("\tfar\n", text)
            self.assertIn("2\n\tname\n\ttype = /obj\n", text)
            self.assertNotIn("513", text)
            reply = r.request("T", "/lists\n1\n512")
            self.assertTrue(reply.startswith(b"0;"))
            lists = reply[2:].decode()
            self.assertEqual(lists, '1 = list("kind" = "scalars","length" = 1)\n'
                                    '2 = list("kind" = "scalars","length" = 2)\n\t1\n\t\tkey = "k"\n'
                                    '10 = list("kind" = "scalars","length" = 10)\n')
            self.assertTrue(r.request("T", "/lists\n5\n1").startswith(b"ERR:"))
            self.assertEqual(r.request("T", "/nothing"), b"0;")
        finally:
            r.close()

    def test_last_write_wins_and_dir_grouping(self):
        batch = record("/a/1", 1) + record("/a/1-x/b", 2) + record("/a/1/c", 3) + record("/a/1", 4)
        out, summary = self.write("dup.stream", [batch])
        self.assertEqual(summary["nodes"], 3)
        r = Helper(self.exe, "read", out)
        try:
            v, _ = parse_token(r.request("G", "/a/1"))
            self.assertEqual(v, 4.0)
            names, _ = parse_token(r.request("D", "/a"))
            self.assertEqual(sorted(n[0] for n in names), ["1", "1-x"])
        finally:
            r.close()

    def test_blobs_are_deduplicated(self):
        batch = "".join(record(f"/entries/0/{i}/icon", {"kind": "value", "value": Raw(ICON_TEXT)}) for i in range(1, 6))
        batch += "".join(record(f"/entries/0/{i}/type", Path_("/obj")) for i in range(1, 6))
        out, summary = self.write("blobs.stream", [batch])
        self.assertEqual(summary["blobs"], 1)
        self.assertEqual(summary["blob_refs"], 5)
        r = Helper(self.exe, "read", out)
        try:
            v, _ = parse_token(r.request("G", "/entries/0/3/icon"))
            text = v[1][1].text
            self.assertTrue(text.startswith('filedata("name=t.dmi;length=4;crc32=0x0;encoding=base64",{"'), text)
            self.assertIn("AAECAw==", text)
        finally:
            r.close()

    def test_validation_reports_missing_references(self):
        batch = record("/entries/0/1/type", Path_("/obj"))
        batch += record("/entries/0/1/owner", {"kind": "entry", "ref": 7})
        batch += record("/entries/0/1/items", {"kind": "list", "ref": 3})
        batch += record("/map/1/1/1", 2)
        out, summary = self.write("broken.stream", [batch])
        self.assertFalse(summary["valid"])
        self.assertFalse(summary["published"])
        self.assertFalse(out.exists())
        self.assertEqual(summary["missing_entry_refs"], 2)
        self.assertEqual(summary["missing_lists"], 1)
        _, forced = self.write("broken.stream", [batch], force=True)
        self.assertTrue(forced["published"])

    def facts(self, name: str, records: list[str], needed: str = "", parents: str = "") -> tuple[list[str], str]:
        out, _ = self.write(name, ["".join(records)], force=True)
        h = Helper(self.exe, "read", out)
        lines = h.request("P", f"facts={needed}").decode().split("\n")
        held = h.request("P", f"parents={parents}").decode() if parents else ""
        h.close()
        return lines, held

    LEVEL = [
        record("/entries/0/1/type", Path_("/turf/grass")),
        record("/entries/0/1/content", ["2;3"]),
        record("/entries/0/2/type", Path_("/obj/chest")),
        record("/entries/0/2/content", ["4"]),
        record("/entries/0/3/type", Path_("/obj/chest")),
        record("/entries/0/4/type", Path_("/obj/coin")),
        record("/entries/0/7/type", Path_("/turf/grass")),
        record("/entries/0/8/type", Path_("/turf/grass")),
        record("/entries/0/4/owner", {"kind": "value", "value": "someone"}),
        record("/entries/0/4/kept", {"kind": "value", "value": 1}),
        record("/entries/0/3/kept", 0),
        record("/entries/0/3/base", Path_("/area/shore")),
        record("/entries/0/3/seen", {"kind": "turf", "x": 9, "y": 40, "z": 2}),
        record("/entries/0/2/home", {"kind": "area", "x": 3, "y": 4, "z": 1, "type": Path_("/area/shore")}),
        record("/entries/0/4/home", {"kind": "area", "x": 3, "y": 4, "z": 1, "type": Path_("/area/shore")}),
        record("/entries/0/4/zone", {"kind": "zone", "id": "z:1", "type": Path_("/area/town")}),
        record("/entries/0/4/link", {"kind": "level_link", "id": 5}),
        record("/entries/0/4/items", {"kind": "list", "ref": 1}),
        record("/lists/1/length", 1),
        record("/lists/1/1/key", {"kind": "turf", "x": 12, "y": 1, "z": 1}),
        record("/lists/2", {"kind": "scalars", "length": 2, "keys": ["a", 1], "values": [None, "b"]}),
    ]

    def test_facts_name_each_thing_once(self):
        lines, held = self.facts("facts.stream", self.LEVEL, "kept,owner,base,absent", "4,3,99,x")
        self.assertEqual(lines[0], "X\t12\t40\t2")
        types = [line.split("\t")[1:] for line in lines if line[0] == "T"]
        self.assertEqual(sorted(types), [["0", "/turf/grass"], ["1", "/obj/chest"], ["1", "/obj/coin"]])
        self.assertEqual([line for line in lines if line[0] in "AZL"],
                         ["A\t3\t4\t1\t/area/shore", "Z\tz:1\t/area/town", "L\t5"])
        self.assertEqual(sorted(line for line in lines if line[0] == "F"),
                         ["F\tbase\t3=/area/shore", "F\tkept\t3=0,4=1", "F\towner\t4"])
        number = {name: str(i + 1) for i, (_, name) in enumerate(types)}
        grass, chest, coin = (number[name] for name in ("/turf/grass", "/obj/chest", "/obj/coin"))
        self.assertEqual(lines[-1], f"E\t{grass},{chest}*2,{coin},0*2,{grass}*2")
        self.assertEqual(held, "4,2;2,1;1,0;3,1;99,0;")

    def test_facts_of_a_level_that_breaks_the_format(self):
        broken = {
            "raw value": record("/entries/0/4/bad", Raw("matrix(1,0,0,0,1,0)")),
            "bad coordinate": record("/entries/0/4/bad", {"kind": "turf", "x": 1.5, "y": 1, "z": 1}),
            "bad area": record("/entries/0/4/bad", {"kind": "area", "x": 1, "y": 1, "z": 1, "type": "text"}),
            "bad zone": record("/entries/0/4/bad", {"kind": "zone", "id": "a\tb", "type": Path_("/area")}),
            "bad level link": record("/entries/0/4/bad", {"kind": "level_link", "id": 0}),
            "bad entry reference": record("/entries/0/4/bad", {"kind": "entry", "ref": -1}),
            "bad list reference": record("/entries/0/4/bad", {"kind": "list"}),
            "unknown value": record("/entries/0/4/bad", {"kind": "bogus"}),
            "level link in a list": record("/lists/1/1/value", {"kind": "level_link", "id": 5}),
            "bad scalar list": record("/lists/2", {"kind": "scalars", "length": 3, "keys": ["a"], "values": [None]}),
            "bad list length": record("/lists/1/length", -1),
            "bad contents": record("/entries/0/3/content", ["4x"]),
            "contents are no list": record("/entries/0/3/content", "4"),
            "entry held twice": record("/entries/0/3/content", ["4"]),
            "entry without a type": record("/entries/0/9/name", "nameless"),
            "unexpected node": record("/entries/0/4/bad/deeper", 1),
        }
        for why, change in broken.items():
            with self.subTest(why):
                lines, _ = self.facts("broken-facts.stream", [*self.LEVEL, change])
                self.assertEqual(len(lines), 1)
                self.assertTrue(lines[0].startswith(f"B\t{why}"), lines[0])

    def test_shelf_gives_entries_as_the_library_reads_them(self):
        extra = [
            record("/entries/0/2/items", {"kind": "list", "ref": 2}),
            record("/entries/0/2/more", {"kind": "list", "ref": 3}),
            record("/entries/0/2/owner", {"kind": "entry", "ref": 1}),
            record("/entries/0/2/name", "chest;5:"),
            record("/entries/0/2/size", -0.125),
            record("/entries/0/2/gone", None),
            record("/entries/0/2/odd", Raw("matrix(1,0,0,0,1,0)")),
            record("/entries/0/2/kept", {"kind": "value", "value": 1}),
            record("/entries/1/513/type", Path_("/obj/coin")),
            record("/lists/3", {"kind": "scalars", "length": 1, "keys": ["a", 1], "values": [None]}),
        ]
        out, _ = self.write("shelf.stream", ["".join([*self.LEVEL, *extra])], force=True)
        h = Helper(self.exe, "read", out)
        shelf = h.request("P", "shelf=0").decode()
        # Each entry with its fields in path order; what the library can't put
        # into a thing itself is a "?".
        chest = ("E2;7:contentC1;S1:44:goneN4:home?5:itemsG2;2;S1:aNF1;S1:b4:keptF1;4:moreK3;"
                 "4:nameS8:chest;5:3:odd?5:ownerH1;4:sizeF-0.125;4:typeP10:/obj/chest")
        self.assertTrue(shelf.startswith("E1;7:contentC1;S3:2;34:typeP11:/turf/grass" + chest + "E3;"), shelf)
        self.assertIn("5:itemsK1;", shelf)  # a list with more than plain values
        self.assertEqual(h.request("P", "shelf=1").decode(), "E513;4:typeP9:/obj/coin")
        self.assertEqual(h.request("P", "shelf=2").decode(), "")
        self.assertEqual(h.request("P", "shelf=x").decode(), "ERR:bad shelf")
        h.close()
        out, _ = self.write("deep-shelf.stream", ["".join([*self.LEVEL, record("/entries/0/4/kept/deeper", 1)])], force=True)
        h = Helper(self.exe, "read", out)
        self.assertEqual(h.request("P", "shelf=0").decode(), "ERR:unexpected node on the shelf")
        h.close()

    def test_a_list_as_the_library_reads_it(self):
        records = [
            record("/entries/0/1/type", Path_("/turf/grass")),
            record("/lists/4", {"kind": "scalars", "length": 2, "keys": ["a", 1], "values": [Path_("/obj/coin"), None]}),
            record("/lists/5/length", 4),
            record("/lists/5/1/key", {"kind": "entry", "ref": 1}),
            record("/lists/5/1/value", {"kind": "list", "ref": 4}),
            record("/lists/5/2/key", {"kind": "value", "value": "b;"}),
            record("/lists/5/2/value", {"kind": "value", "value": Raw("icon('a.dmi')")}),
            record("/lists/5/3/key", {"kind": "list", "ref": 5}),
            record("/lists/5/4/key", {"kind": "turf", "x": 1, "y": 2, "z": 3}),
            record("/lists/6/length", 0),
        ]
        out, _ = self.write("lists.stream", ["".join(records)], force=True)
        h = Helper(self.exe, "read", out)
        self.assertEqual(h.request("P", "list=4").decode(), "G4;2;S1:aP9:/obj/coinF1;N")
        self.assertEqual(h.request("P", "list=5").decode(), "L4;H1;G4;2;S1:aP9:/obj/coinF1;NS2:b;?K5;N?N")
        self.assertEqual(h.request("P", "list=6").decode(), "L0;")
        self.assertEqual(h.request("P", "list=7").decode(), "?")
        self.assertEqual(h.request("P", "list=0").decode(), "ERR:bad list")
        self.assertEqual(h.request("P", "list=x").decode(), "ERR:bad list")
        h.close()

    def test_savefile_subtree_text(self):
        text = (
            "\ntype = /obj/item\nname = list(\"kind\" = \"value\",\"value\" = \"knife\")\n"
            "icon = list(\"kind\" = \"value\",\"value\" = " + ICON_TEXT + ")\n"
            "app = list(\"kind\" = \"value\",\"value\" = appearance(,,3,,,,\"o\"))\n"
            "thing = object(\".0\")\n\t.0\n\t\ttype = /datum/thing\n\t\ta = 5\n"
            "sub\n\tdeep = -9.9999997473787516355514526367188e-06\n"
        )
        out, summary = self.write("subtree.stream", [subtree("/entries/0/9", text)])
        self.assertTrue(summary["published"], summary)
        self.assertEqual(summary["blobs"], 1)
        r = Helper(self.exe, "read", out)
        try:
            v, _ = parse_token(r.request("G", "/entries/0/9/type"))
            self.assertEqual(v.path, "/obj/item")
            v, _ = parse_token(r.request("G", "/entries/0/9/app"))
            self.assertEqual(v[1][1].text, 'appearance(,,3,,,,"o")')
            v, _ = parse_token(r.request("G", "/entries/0/9/thing"))
            self.assertEqual(v.text, 'object(".0")\n.0\n\ttype = /datum/thing\n\ta = 5\n')
            v, _ = parse_token(r.request("G", "/entries/0/9/sub/deep"))
            self.assertAlmostEqual(v, -1e-5, places=9)
            self.assertEqual(r.request("G", "/entries/0/9/thing/.0/type"), b"?")
        finally:
            r.close()

    def test_scalar_list_node_defines_the_list(self):
        # Value format 2 writes an all-scalar list as the one node /lists/<id>.
        batch = record("/entries/0/1/type", Path_("/obj"))
        batch += record("/entries/0/1/tags", {"kind": "list", "ref": 4})
        batch += record("/lists/4", {"kind": "scalars", "length": 1, "keys": ["a"], "values": [None]})
        _, summary = self.write("scalars.stream", [batch])
        self.assertTrue(summary["valid"], summary)
        self.assertEqual(summary["missing_lists"], 0)

    def test_write_mode_reads_back_the_last_value(self):
        out = self.tmp / "late.stream"
        h = Helper(self.exe, "write", out)
        try:
            self.assertEqual(h.request("W", record("/entries/0/1/type", Path_("/turf")) + record("/entries/0/1/content", ["1"])), b"OK")
            v, _ = parse_token(h.request("G", "/entries/0/1/content"))
            self.assertEqual(v, [("1",)])
            self.assertEqual(h.request("W", record("/entries/0/1/content", ["1", "2"])), b"OK")
            v, _ = parse_token(h.request("G", "/entries/0/1/content"))
            self.assertEqual(v, [("1",), ("2",)])
            self.assertEqual(h.request("G", "/entries/0/2/content"), b"?")
            summary = json.loads(h.request("F", ""))
        finally:
            h.close()
        self.assertTrue(summary["published"], summary)
        r = Helper(self.exe, "read", out)
        try:
            v, _ = parse_token(r.request("G", "/entries/0/1/content"))
            self.assertEqual(v, [("1",), ("2",)])
        finally:
            r.close()

    def test_seek_finds_a_subtree_start(self):
        batch = "".join(record(p, 1) for p in ("/lists/12", "/lists/12/1/key", "/lists/120", "/lists/2/length", "/entries/1/600/type"))
        out, _ = self.write("seek.stream", [batch], force=True)
        r = Helper(self.exe, "read", out)
        try:
            order = ["/entries/1/600/type", "/lists/12", "/lists/12/1/key", "/lists/120", "/lists/2/length"]
            self.assertEqual(int(r.request("K", "/lists/12")), order.index("/lists/12"))
            self.assertEqual(int(r.request("K", "/lists/12/")), order.index("/lists/12/1/key"))
            self.assertEqual(int(r.request("K", "/lists/3")), len(order))
            self.assertEqual(int(r.request("K", "/entries/1/")), 0)
        finally:
            r.close()

    def test_incomplete_file_is_rejected(self):
        out = self.tmp / "partial.stream"
        h = Helper(self.exe, "write", out)
        self.assertEqual(h.request("W", record("/a", 1)), b"OK")
        h.proc.kill()
        h.proc.wait()
        h.proc.stdin.close()
        h.proc.stdout.close()
        self.assertFalse(out.exists())
        r = Helper(self.exe, "read", Path(str(out) + ".tmp"))
        reply = r.request("S")
        self.assertTrue(reply.startswith(b"ERR:"), reply)

    def test_failed_publish_keeps_the_previous_save(self):
        # The helper must never delete the published save before the new one
        # replaces it: a failed rename (forced here with an LD_PRELOAD shim)
        # or a crash between the two steps would otherwise leave no save.
        import os
        import subprocess
        cc = find_c_compiler()
        if not sys.platform.startswith("linux") or not cc:
            return
        shim_src = self.tmp / "fail_rename.c"
        shim_src.write_text(
            "#include <errno.h>\n"
            "int rename(const char *from, const char *to) { (void)from; (void)to; errno = EACCES; return -1; }\n"
        )
        shim = self.tmp / "fail_rename.so"
        subprocess.run([cc, "-shared", "-fPIC", "-o", str(shim), str(shim_src)], check=True)
        out, summary = self.write("kept.stream", [record("/a", 1)])
        self.assertTrue(summary["published"], summary)
        h = Helper(self.exe, "write", out, env={**os.environ, "LD_PRELOAD": str(shim)})
        self.assertEqual(h.request("W", record("/a", 2)), b"OK")
        failed = json.loads(h.request("F", ""))
        h.close()
        self.assertTrue(failed["valid"], failed)
        self.assertFalse(failed["published"], failed)
        self.assertTrue(out.exists(), "a failed publish deleted the previous save")
        r = Helper(self.exe, "read", out)
        try:
            v, _ = parse_token(r.request("G", "/a"))
            self.assertEqual(v, 1)
        finally:
            r.close()

    def follow_next(self, reader) -> tuple[str, list[str], str]:
        """One "@next" reply as (kind, rewritten paths, note)."""
        reply = reader.request("G", "@next").decode()
        if reply == "W":
            return "W", [], ""
        self.assertNotIn("ERR:", reply)
        head, rest = reply.split("\n", 1)
        lines = rest.split("\n", int(head[1:]))
        return head[0], lines[:-1], lines[-1]

    def test_follow_reads_a_stream_while_it_is_written(self):
        out = self.tmp / "live.stream"
        plain, _ = self.write("live-plain.stream", [
            record("/generation", "g1") + record("/entries/0/2/type", "b") + record("/entries/0/10/type", "j")
            + tok_str("T", "/entries/0/2/icon|. = " + ICON_TEXT),
            record("/entries/0/3/type", "c") + tok_str("T", "/entries/0/3/icon|. = " + ICON_TEXT.replace("AAEC", "AAEE")),
            record("/entries/0/2/content", ["late"]) + record("/entries/0/2/type", "b2"),
        ])
        w = Helper(self.exe, "write", out)
        live = Path(str(out) + ".live")
        first = record("/generation", "g1") + record("/entries/0/2/type", "b") + record("/entries/0/10/type", "j")
        first += tok_str("T", "/entries/0/2/icon|. = " + ICON_TEXT)
        self.assertEqual(w.request("W", first), b"OK")
        self.assertFalse(live.exists(), "a save nobody follows wrote a checkpoint file")
        self.assertEqual(w.request("W", tok_str("C", '{"tiles":[1,2]}\nsecond line')), b"OK")
        r = Helper(self.exe, "read", live)
        self.assertEqual(r.request("G", "/entries/0/2/type"), b"?", "nothing is readable before its checkpoint is taken in")
        self.assertEqual(self.follow_next(r), ("C", [], '{"tiles":[1,2]}\nsecond line'))
        self.assertEqual(self.follow_next(r)[0], "W")
        self.assertEqual(parse_token(r.request("G", "/entries/0/2/type"))[0], "b")
        # Written but not checkpointed: still unknown to the reader.
        self.assertEqual(w.request("W", record("/entries/0/3/type", "c") + tok_str("T", "/entries/0/3/icon|. = " + ICON_TEXT.replace("AAEC", "AAEE"))), b"OK")
        self.assertEqual(self.follow_next(r)[0], "W")
        self.assertEqual(r.request("G", "/entries/0/3/type"), b"?")
        self.assertEqual(w.request("W", tok_str("C", "")), b"OK")
        self.assertEqual(self.follow_next(r), ("C", [], ""))
        self.assertIn(b"AAEE", r.request("T", "/entries/0"))
        self.assertTrue(r.request("P", "").startswith(b"ERR:"), "an unfinished stream cannot be validated")
        # A late write to an earlier node replaces it and is named.
        self.assertEqual(w.request("W", record("/entries/0/2/content", ["late"]) + record("/entries/0/2/type", "b2") + tok_str("C", "late")), b"OK")
        self.assertEqual(self.follow_next(r), ("C", ["/entries/0/2/type"], "late"))
        self.assertEqual(parse_token(r.request("G", "/entries/0/2/type"))[0], "b2")
        summary = json.loads(w.request("F", ""))
        self.assertTrue(summary["published"], summary)
        w.close()
        kind, _, note = self.follow_next(r)
        self.assertEqual((kind, json.loads(note)["nodes"]), ("F", summary["nodes"]))
        self.assertTrue(r.request("G", "@next").startswith(b"ERR:"))
        # The published file is the one a save without checkpoints writes, and both read alike.
        self.assertEqual(out.read_bytes(), plain.read_bytes())
        done = Helper(self.exe, "read", out)
        for op, payload in (("I", "0;100"), ("T", "/entries/0"), ("T", "/entries/0\n2\n3"), ("D", "/entries/0"), ("K", "/entries/0/3")):
            self.assertEqual(r.request(op, payload), done.request(op, payload), (op, payload))
        done.close()
        r.close()
        # A reader that starts after the publish still reads every checkpoint.
        late = Helper(self.exe, "read", live)
        self.assertEqual([self.follow_next(late)[0] for _ in range(4)], ["C", "C", "C", "F"])
        self.assertEqual(parse_token(late.request("G", "/entries/0/2/type"))[0], "b2")
        late.close()
        self.write("live.stream", [record("/a", 1)])
        self.assertFalse(live.exists(), "the next save left the earlier one's checkpoints behind")

    def test_follow_sees_an_abandoned_save_and_ignores_a_torn_checkpoint(self):
        out = self.tmp / "torn.stream"
        live = Path(str(out) + ".live")
        w = Helper(self.exe, "write", out)
        self.assertEqual(w.request("W", record("/a", 1) + tok_str("C", "one")), b"OK")
        r = Helper(self.exe, "read", live)
        self.assertEqual(self.follow_next(r)[2], "one")
        whole = live.read_bytes()
        self.assertEqual(w.request("W", record("/b", 2) + tok_str("C", "two")), b"OK")
        grown = live.read_bytes()
        for cut in range(len(whole), len(grown)):  # every way the second chunk can be half there
            live.write_bytes(grown[:cut])
            self.assertEqual(self.follow_next(r)[0], "W", cut)
        live.write_bytes(grown)
        self.assertEqual(self.follow_next(r)[2], "two")
        self.assertEqual(w.request("A"), b"OK")
        self.assertEqual(self.follow_next(r)[0], "X")
        w.close()
        r.close()
        self.assertFalse(out.exists())
        for damage in (b"C13LIVE\0" + b"\xff\xff\xff\xff" + b"C", b"C13LIVE\0" + b"\x05\0\0\0C\xff\xff\xff\x7f", b"C13LIVE\0" + b"\x04\0\0\0Q\0\0\0"):
            out.with_name("torn.stream.tmp").write_bytes(b"C13STRM\0" + b"\x01\0\0\0\0\0\0\0")
            live.write_bytes(damage)
            bad = Helper(self.exe, "read", live)
            reply = bad.request("G", "@next")
            self.assertTrue(reply.startswith(b"ERR:"), (damage, reply))
            bad.close()

    def test_follow_index_matches_the_finished_one_whatever_the_write_order(self):
        import random
        rng = random.Random(7)
        out = self.tmp / "shuffled.stream"
        w = Helper(self.exe, "write", out)
        r = None
        for part in range(12):
            batch = "".join(record(f"/entries/{rng.randrange(6)}/{rng.randrange(400)}/{rng.choice('abc')}", rng.random()) for _ in range(300))
            self.assertEqual(w.request("W", batch + tok_str("C", str(part))), b"OK")
            r = r or Helper(self.exe, "read", Path(str(out) + ".live"))
            if part % 3 == 2:
                for _ in range(3):
                    self.assertEqual(self.follow_next(r)[0], "C")
        self.assertTrue(json.loads(w.request("F", "force"))["published"])
        w.close()
        done = Helper(self.exe, "read", out)
        self.assertEqual(r.request("I", "0;100000"), done.request("I", "0;100000"))
        done.close()
        r.close()

    def test_bad_record_reports_error(self):
        out = self.tmp / "bad.stream"
        h = Helper(self.exe, "write", out)
        reply = h.request("W", "W2:/aZ")
        self.assertTrue(reply.startswith(b"ERR:"), reply)
        h.request("A")
        h.close()
        self.assertFalse(out.exists())

    def test_ffi_bounds_iter_overflow_and_oversized_frame(self):
        import struct
        out, summary = self.write("bounds.stream", [record("/a", 1) + record("/b", 2)])
        self.assertTrue(summary["published"])
        r = Helper(self.exe, "read", out)
        try:
            # start + max would overflow uint64_t without saturation
            reply = r.request("I", f"1;{2**64 - 1}")
            self.assertTrue(reply.startswith(b"2;"), reply)
            # Oversized pipe frame (> 256 MiB) must cleanly close the helper without OOM
            assert r.proc.stdin and r.proc.stdout
            r.proc.stdin.write(b"W" + struct.pack("<I", 0xFFFFFFFF))
            r.proc.stdin.flush()
            self.assertEqual(r.proc.stdout.read(4), b"")
            self.assertEqual(r.proc.wait(timeout=10), 0)
        finally:
            r.close()

    def test_ffi_wire_parser_bounds(self):
        out = self.tmp / "wire_bounds.stream"
        h = Helper(self.exe, "write", out)
        try:
            # 1. Integer overflow in read_len must be rejected cleanly (not wrap to 0)
            rep = h.request("W", "S2:/aS18446744073709551616:")
            self.assertTrue(rep.startswith(b"ERR:"), rep)
            # 2. Huge list count in a tiny wire frame must not OOM-crash the helper
            rep = h.request("W", "S2:/aL1000000000;")
            self.assertTrue(rep.startswith(b"ERR:"), rep)
            # 3. Excessively deep nested wire list (> SAVESTREAM_MAX_VALUE_DEPTH) must fail cleanly
            deep_wire = "S2:/a" + ("L1;" * 140) + "N" + ("." * 140)
            rep = h.request("W", deep_wire)
            self.assertTrue(rep.startswith(b"ERR:"), rep)
            # 4. Excessively deep nested savefile list inside X must fail cleanly
            deep_sf = ("list(" * 140) + "1" + (")" * 140)
            rep = h.request("W", f"S2:/aX{len(deep_sf)}:{deep_sf}")
            self.assertTrue(rep.startswith(b"ERR:"), rep)
            # Helper must still be alive and responsive after all rejected frames
            self.assertEqual(h.request("W", record("/ok", 1)), b"OK")
        finally:
            h.close()


if __name__ == "__main__":
    unittest.main()
