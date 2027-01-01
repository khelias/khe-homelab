"""Runs export-cards.py against a made-up GitHub on this machine: python3 <this file>."""

import http.server
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import unittest

SCRIPT = pathlib.Path(__file__).with_name("export-cards.py")


def card(number, comments=0, counted=None):
    return {
        "number": number,
        "title": f"Kaart {number}",
        "comments": {
            "totalCount": comments if counted is None else counted,
            "nodes": [{"body": "jah"}] * comments,
        },
    }


class GitHub(http.server.BaseHTTPRequestHandler):
    """Gives server.pages one by one, each asked for by the cursor the last one named."""

    def do_POST(self):
        asked = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        at = int(asked["variables"]["after"] or 0)
        pages, total = self.server.pages, self.server.total
        answer = self.server.answer or {
            "data": {
                "repository": {
                    "issues": {
                        "totalCount": sum(map(len, pages)) if total is None else total,
                        "pageInfo": {"hasNextPage": at + 1 < len(pages), "endCursor": str(at + 1)},
                        "nodes": pages[at],
                    }
                }
            }
        }
        allowed = self.headers["Authorization"] == "Bearer made-up"
        self.server.asked += 1
        busy = self.server.asked <= self.server.busy
        self.send_response(502 if busy else 200 if allowed else 401)
        self.end_headers()
        self.wfile.write(json.dumps(answer).encode())

    def log_message(self, *_):
        pass


class ExportTest(unittest.TestCase):
    def export(self, pages=((),), total=None, answer=None, token="made-up\n", before=None, marked=False, busy=0):
        with http.server.HTTPServer(("127.0.0.1", 0), GitHub) as server, tempfile.TemporaryDirectory() as tmp:
            server.pages, server.total, server.answer = [list(p) for p in pages], total, answer
            server.asked, server.busy = 0, busy
            threading.Thread(target=server.serve_forever, daemon=True).start()
            key, out = pathlib.Path(tmp, "token"), pathlib.Path(tmp, "cards.json")
            marker = pathlib.Path(tmp, ".cards-exported")
            if token is not None:
                key.write_text(token)
            if marked:
                marker.touch()
            if before is not None:
                out.write_text(before)
            run = subprocess.run(
                [sys.executable, SCRIPT, key, out, marker],
                capture_output=True,
                text=True,
                env={
                    **os.environ,
                    "KHE_GITHUB_GRAPHQL": f"http://127.0.0.1:{server.server_port}/",
                    "KHE_GITHUB_PAUSES": "0 0 0",
                },
            )
            self.asked = server.asked
            server.shutdown()
            left = sorted(p.name for p in pathlib.Path(tmp).iterdir() if p != key)
            if marked:
                left.remove(marker.name)
            return run, out.read_text() if out.exists() else None, left

    def refused(self, why, **github):
        run, text, left = self.export(**github)
        self.assertEqual(run.returncode, 1)
        self.assertIn(why, run.stderr)
        self.assertNotIn("made-up", run.stdout + run.stderr)
        self.assertEqual((text, left), (None, []))

    def test_every_page_is_written(self):
        run, text, left = self.export(pages=[[card(1, comments=2), card(2)], [card(3)]])
        self.assertEqual((run.returncode, run.stdout), (0, "3 cards\n"), run.stderr)
        self.assertEqual([c["number"] for c in json.loads(text)], [1, 2, 3])
        self.assertIn("Kaart 1", text)
        self.assertEqual(left, [".cards-exported", "cards.json"])

    def test_no_token_yet(self):
        run, text, left = self.export(pages=[[card(1)]], token=None)
        self.assertEqual((run.returncode, text, left), (0, None, []))
        self.assertIn("not exported", run.stdout)

    def test_a_token_lost_after_an_export(self):
        self.refused("No such file", pages=[[card(1)]], token=None, marked=True)

    def test_a_list_cut_short(self):
        self.refused("fewer cards than it counts", pages=[[card(1)]], total=2)
        self.refused("fewer cards than it counts", pages=[[]])

    def test_a_card_with_comments_left_out(self):
        self.refused("more than 100 comments", pages=[[card(1, comments=1, counted=101)]])

    def test_a_busy_github_is_asked_again(self):
        run, text, _ = self.export(pages=[[card(1)], [card(2)]], busy=3)
        self.assertEqual((run.returncode, len(json.loads(text))), (0, 2), run.stderr)
        self.refused("GitHub answered 502", pages=[[card(1)]], busy=4)

    def test_a_dead_token_is_not_tried_again(self):
        self.refused("GitHub answered 401", pages=[[card(1)]], token="old")
        self.assertEqual(self.asked, 1)

    def test_a_token_that_does_not_see_the_repo(self):
        answer = {"data": {"repository": None}, "errors": [{"type": "NOT_FOUND"}]}
        self.refused("answered with an error", answer=answer)

    def test_a_refusal_keeps_the_file_that_was_there(self):
        run, text, _ = self.export(pages=[[card(1)]], token="old", before="[]")
        self.assertEqual((run.returncode, text), (1, "[]"))


if __name__ == "__main__":
    unittest.main()
