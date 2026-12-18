#!/usr/bin/env python3
"""Runs check-names.py on made-up names: python3 scripts/test-check-names.py"""
import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check-names.py")
LIST = "# people\n高橋 ナオ\nRobin Nakano\nrobin.nakano@example.com\nnao\n"


class CheckNames(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = folder.name
        self.git("init", "-q")

    def git(self, *args):
        settings = ["-c", "user.name=t", "-c", "user.email=t@example.org", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"]
        subprocess.run(["git", *settings, *args], cwd=self.folder, check=True, capture_output=True)

    def write(self, path, text):
        with open(os.path.join(self.folder, path), "wb") as f:
            f.write(text.encode())

    def run_check(self, *args, names=LIST):
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(PII_DENYLIST=names, KIKITORI_DENYLIST=os.path.join(self.folder, "no list"))
        run = subprocess.run([sys.executable, SCRIPT, *args], cwd=self.folder, env=env, capture_output=True, text=True)
        for name in ("高橋", "ナオ", "robin", "nakano"):
            self.assertNotIn(name, (run.stdout + run.stderr).lower(), "the output shows a name")
        return run.returncode, run.stdout.splitlines()

    def test_finds_every_way_to_write_a_name(self):
        for text in ("高橋 ナオ", "高橋ナオ", "高橋\u3000ﾅｵ", "高 橋\nナ オ", "ROBIN  NAKANO", "ｒｏｂｉｎｎａｋａｎｏ", "x=Robin.Nakano@Example.com;",
                     "\\u9ad8\\u6a4b\\u30ca\\u30aa", "高橋\u200bナオ", "by Nao."):
            self.write("a.txt", f"first\n{text}\n")
            self.assertEqual(self.run_check("files", "a.txt"), (1, ["a.txt:2"]), repr(text))

    def test_leaves_other_text_alone(self):
        self.write("a.txt", "高橋 花子\nRobin\nnaoko, kanao\nnakano@example.com\n")
        self.assertEqual(self.run_check("files", "a.txt")[0], 0)

    def test_does_not_print_a_path_with_a_name(self):
        self.write("高橋ナオ.txt", "nothing")
        self.assertEqual(self.run_check("files", "."), (1, ["(a file whose path holds a name)"]))

    def test_staged_reads_what_is_staged(self):
        self.write("a.txt", "高橋 ナオ\n")
        self.git("add", "a.txt")
        self.write("a.txt", "clean\n")
        self.assertEqual(self.run_check("staged"), (1, ["a.txt:1"]))
        self.git("add", "a.txt")
        self.assertEqual(self.run_check("staged")[0], 0)

    def test_history_finds_what_was_removed_again(self):
        for text, message in (("clean", "start"), ("高橋 ナオ", "add"), ("clean again", "for Robin Nakano")):
            self.write("a.txt", text)
            self.git("add", "a.txt")
            self.git("commit", "-q", "-m", message)
        code, lines = self.run_check("history")
        self.assertEqual((code, sorted(line.split(" ", 2)[2] for line in lines)), (1, ["a.txt:1", "message:1"]))

    def test_message(self):
        self.write("message", "Fix\n\nThanks to robin nakano\n")
        self.assertEqual(self.run_check("message", "message"), (1, ["message:3"]))

    def test_without_a_list(self):
        self.assertEqual(self.run_check("files", names="")[0], 2)
        self.assertEqual(self.run_check("files", "--if-listed", names="")[0], 0)
        self.assertEqual(self.run_check("files", names="# nobody\n")[0], 2)


if __name__ == "__main__":
    unittest.main()
