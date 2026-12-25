"""Tests for speaktext_tts.py that need only the standard library.

Run: python3 -m unittest discover -s SpeakText/python -v
"""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import speaktext_tts as tts  # noqa: E402

SCRIPT = os.path.join(HERE, "speaktext_tts.py")


def chunk_texts(text):
    return [text[a:b] for a, b, _ in tts.split_chunks(text)]


def u16_slice(text, loc, length):
    return text.encode("utf-16-le")[2 * loc: 2 * (loc + length)].decode("utf-16-le")


class ChunkingTests(unittest.TestCase):
    def test_splits_sentences(self):
        self.assertEqual(
            chunk_texts("The first sentence is here. And here is the second one! Is this the third one?"),
            ["The first sentence is here.", "And here is the second one!", "Is this the third one?"],
        )

    def test_keeps_abbreviations_initials_and_decimals_together(self):
        text = "Dr. Smith met J. R. Doe at 3.5 p.m. in the U.S. office today. Then they both left the building."
        self.assertEqual(
            chunk_texts(text),
            ["Dr. Smith met J. R. Doe at 3.5 p.m. in the U.S. office today.", "Then they both left the building."],
        )

    def test_newlines_split(self):
        self.assertEqual(
            chunk_texts("A heading line that stands alone\nThen a paragraph that follows it."),
            ["A heading line that stands alone", "Then a paragraph that follows it."],
        )

    def test_merges_short_sentences(self):
        self.assertEqual(chunk_texts("Hi. Yes. This one is long enough to stand."), ["Hi. Yes. This one is long enough to stand."])

    def test_folds_unspeakable_fragments(self):
        self.assertEqual(
            chunk_texts("This sentence trails off into nothing... ... And then this one continues on."),
            ["This sentence trails off into nothing... ...", "And then this one continues on."],
        )

    def test_splits_long_sentences_at_clauses(self):
        text = ", ".join(["this is a fairly long clause of words"] * 12) + "."
        chunks = chunk_texts(text)
        self.assertGreater(len(chunks), 1)
        self.assertTrue(all(len(c) <= 280 for c in chunks))
        self.assertEqual(" ".join(chunks).replace("  ", " "), text)

    def test_tail_pauses(self):
        chunks = tts.split_chunks("First full sentence here. Second, and final, sentence here.")
        self.assertEqual([c[2] for c in chunks], [0.3, 0.3])

    def test_empty_and_whitespace(self):
        self.assertEqual(tts.split_chunks(""), [])
        self.assertEqual(tts.split_chunks("   \n  "), [])


class WorkerTests(unittest.TestCase):
    """Drive `--serve` over its JSON lines protocol, as the app does."""

    def setUp(self):
        self.cache = tempfile.mkdtemp(prefix="speaktext-test-cache-")
        self.proc = subprocess.Popen(
            [sys.executable, SCRIPT, "--serve"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8",
        )
        self.events = []
        self.cond = threading.Condition()
        threading.Thread(target=self._read, daemon=True).start()
        threading.Thread(target=self.proc.stderr.read, daemon=True).start()
        self.wait_for(lambda e: e.get("type") == "ready")

    def tearDown(self):
        self.proc.stdin.close()
        self.proc.wait(timeout=10)
        self.proc.stdout.close()
        self.proc.stderr.close()

    def _read(self):
        for line in self.proc.stdout:
            event = json.loads(line)  # every stdout line must be protocol JSON
            with self.cond:
                self.events.append(event)
                self.cond.notify_all()

    def send(self, **msg):
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()

    def speak(self, rid, text, voice="default"):
        self.send(cmd="speak", id=rid, model="selftest", text=text, voice=voice, cache_dir=self.cache)

    def wait_for(self, predicate, timeout=20):
        deadline = time.time() + timeout
        with self.cond:
            while True:
                for e in self.events:
                    if predicate(e):
                        return e
                remaining = deadline - time.time()
                if remaining <= 0:
                    self.fail(f"timed out; events so far: {self.events}")
                self.cond.wait(remaining)

    def of(self, rid, kind):
        return [e for e in self.events if e.get("id") == rid and e.get("type") == kind]

    def test_streams_chunks_with_word_timings(self):
        text = "Hello 👋 world, this is the first sentence. And here is the second sentence for you."
        self.speak("a", text)
        self.wait_for(lambda e: e.get("id") == "a" and e["type"] in ("done", "error"))
        self.assertEqual(self.of("a", "error"), [])
        plan = self.of("a", "plan")[0]["chunks"]
        chunks = self.of("a", "chunk")
        self.assertEqual(len(plan), 2)
        self.assertEqual([c["index"] for c in chunks], [0, 1])
        for c in chunks:
            self.assertTrue(os.path.exists(c["path"]))
            self.assertFalse(c["cached"])
        words = [u16_slice(text, w["loc"], w["len"]) for c in chunks for w in c["words"]]
        self.assertEqual(words, ["Hello", "world,", "this", "is", "the", "first", "sentence.",
                                 "And", "here", "is", "the", "second", "sentence", "for", "you."])
        self.assertEqual(u16_slice(text, plan[1]["loc"], plan[1]["len"]), "And here is the second sentence for you.")

    def test_repeat_is_served_from_cache(self):
        text = "Caching should make this sentence instant. And this second one as well."
        self.speak("first", text)
        self.wait_for(lambda e: e.get("id") == "first" and e["type"] == "done")
        self.speak("again", text)
        self.wait_for(lambda e: e.get("id") == "again" and e["type"] == "done")
        self.assertEqual([c["cached"] for c in self.of("again", "chunk")], [True, True])
        self.assertEqual(
            [c["path"] for c in self.of("again", "chunk")],
            [c["path"] for c in self.of("first", "chunk")],
        )

    LONG = (
        "The first sentence sets the scene for everyone. "
        "A second sentence adds a little more detail here. "
        "The third sentence is the one that will be edited later. "
        "Then a fourth sentence keeps the story moving along. "
        "Finally the fifth sentence brings it all to a close."
    )

    def cached_flags(self, rid):
        return [c["cached"] for c in self.of(rid, "chunk")]

    def test_editing_one_word_regenerates_only_its_sentence(self):
        self.speak("orig", self.LONG)
        self.wait_for(lambda e: e.get("id") == "orig" and e["type"] == "done")
        edited = self.LONG.replace("will be edited", "has been edited")
        self.speak("edited", edited)
        self.wait_for(lambda e: e.get("id") == "edited" and e["type"] == "done")
        self.assertEqual(self.cached_flags("edited"), [True, True, False, True, True])

    def test_appending_keeps_every_earlier_sentence_cached(self):
        self.speak("orig", self.LONG)
        self.wait_for(lambda e: e.get("id") == "orig" and e["type"] == "done")
        self.speak("longer", self.LONG + " An extra sentence is appended at the end.")
        self.wait_for(lambda e: e.get("id") == "longer" and e["type"] == "done")
        self.assertEqual(self.cached_flags("longer"), [True, True, True, True, True, False])

    def test_cancel_stops_after_current_chunk(self):
        text = " ".join(f"This is slow sentence number {i} of ten." for i in range(10))
        self.speak("slow", text, voice="slow")
        self.wait_for(lambda e: e.get("id") == "slow" and e["type"] == "chunk")
        self.send(cmd="cancel", id="slow")
        self.wait_for(lambda e: e.get("id") == "slow" and e["type"] in ("cancelled", "done"))
        self.assertEqual(len(self.of("slow", "cancelled")), 1)
        self.assertLess(len(self.of("slow", "chunk")), 10)
        # The worker is still usable afterwards.
        self.speak("next", "The worker keeps going after a cancel.")
        self.wait_for(lambda e: e.get("id") == "next" and e["type"] == "done")

    def test_library_output_cannot_corrupt_protocol(self):
        original = tts.GENERATORS  # noqa: F841 - the worker is a separate process
        noisy = (
            "import os, sys\n"
            "print('junk from python print')\n"
            "os.write(1, b'junk from C-level write\\n')\n"
        )
        # Run a worker whose selftest engine also writes junk to stdout.
        proc = subprocess.run(
            [sys.executable, "-c",
             f"import sys; sys.argv=['x','--serve']; sys.path.insert(0, {HERE!r}); import speaktext_tts as t\n"
             f"orig = t.generate_selftest\n"
             f"def noisy(*a, **k):\n"
             f"    exec({noisy!r})\n"
             f"    return orig(*a, **k)\n"
             f"t.GENERATORS['selftest'] = noisy\n"
             f"t.main()"],
            input=json.dumps({"cmd": "speak", "id": "n", "model": "selftest", "text": "Noisy library here.", "cache_dir": self.cache}) + "\n",
            capture_output=True, text=True, timeout=30,
        )
        events = [json.loads(line) for line in proc.stdout.splitlines()]  # all must be JSON
        self.assertEqual([e["type"] for e in events], ["ready", "plan", "chunk", "done"])
        self.assertIn("junk from python print", proc.stderr)
        self.assertIn("junk from C-level write", proc.stderr)

    def test_unknown_model_reports_error(self):
        self.send(cmd="speak", id="bad", model="nope", text="Hello there.", cache_dir=self.cache)
        event = self.wait_for(lambda e: e.get("id") == "bad" and e["type"] == "error")
        self.assertIn("Unknown model", event["message"])


class WarmupTests(unittest.TestCase):
    def run_warmup(self, *args):
        return subprocess.run([sys.executable, SCRIPT, "--warmup", *args],
                              capture_output=True, text=True, timeout=60)

    def test_speaks_once_per_voice_and_leaves_no_audio(self):
        before = set(os.listdir(tempfile.gettempdir()))
        r = self.run_warmup("selftest", tempfile.gettempdir(), "default", "slow", "default")
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "ok"), r.stderr)
        self.assertEqual(r.stderr.count("speaking a test sentence"), 2)  # duplicate voice skipped
        left = {f for f in set(os.listdir(tempfile.gettempdir())) - before if f.startswith("speaktext_warmup_")}
        self.assertEqual(left, set())

    def test_failure_exits_nonzero(self):
        r = self.run_warmup("no-such-engine", tempfile.gettempdir())
        self.assertEqual(r.returncode, 1)
        self.assertIn("ERROR", r.stdout)


if __name__ == "__main__":
    unittest.main()
