#!/usr/bin/env python3
"""Runs check-leaks.py on a made-up meeting and in new repositories: python3 scripts/test-check-leaks.py"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ID = "20260102-030405"
TITLE = "青葉計画 第三回の相談"
QUOTE = "青い倉庫の鍵は、来週の火曜日までに三本つくっておきます。"
SEGMENTS = [("other", "屋上の温室に、新しい棚を二つ運びこむ話でしたね。"), ("me", QUOTE), ("other", "ありがとうございます。よろしくお願いします。"), ("other", "The lanterns on the north bridge need a new coat of paint.")]
PEOPLE = ["高橋 ナオ", "Robin Nakano", "鵺 まい"]
SECRETS = ["青い倉庫", "青葉計画", "高橋", "ナオ", "nakano", "まい", ID]
PNG = b"\x89PNG\r\n\x1a\n" + bytes(range(256))
# In two parts, so that the check does not stop this file.
REAL, ACTUAL, FIRST, CALL = "本物の" + "会議", "実際の" + "会議", "会議" + "1", "real" + " call"
RECORDING = b"caff\0\1\0\0desc" + bytes(64)


def clean_environment():
    # Without this, a hook of git that runs these tests would point them at the real repository.
    return {k: v for k, v in os.environ.items() if not k.startswith("GIT_") and k not in ("PII_DENYLIST", "KIKITORI_DENYLIST")}


class Case(unittest.TestCase):
    """A clone with the real hooks, an empty remote on this disk, and a home folder with one made-up meeting."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.base = os.path.realpath(folder.name)
        self.clone, self.home = os.path.join(self.base, "clone"), os.path.join(self.base, "home")
        self.data = os.path.join(self.home, "Library/Application Support/kikitori")
        self.meeting = os.path.join(self.data, "meetings", ID)
        os.makedirs(self.meeting)
        self.save("meeting.json", {"version": 1, "id": ID, "state": "done", "startedAt": "2026-01-01T18:04:05Z", "title": TITLE})
        self.save("transcript.json", {"version": 1, "meetingId": ID, "pass": "final", "segments": [
            {"speaker": who, "start": i, "end": i + 1, "text": text} for i, (who, text) in enumerate(SEGMENTS)]})
        with open(os.path.join(self.meeting, "speakers.jsonl"), "w", encoding="utf-8") as f:
            f.write("".join(json.dumps({"start": 0, "end": 1, "source": "ax", "name": name}) + "\n" for name in PEOPLE) + '{"start": 3, "en')
        self.command("git", "init", "-q", "--bare", "-b", "main", os.path.join(self.base, "remote"), folder=self.base)
        self.command("git", "init", "-q", "-b", "main", self.clone, folder=self.base)
        for part in ("scripts", ".githooks", "Packages/MeetingSpeakers/Scenes/allowed-texts.txt"):
            source, target = os.path.join(ROOT, part), os.path.join(self.clone, part)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            shutil.copytree(source, target, ignore=shutil.ignore_patterns("__pycache__", "test-*")) if os.path.isdir(source) else shutil.copy(source, target)
        # The only thing that the copy does differently.
        with open(os.path.join(self.clone, "scripts/leaks/repo.py"), "a", encoding="utf-8") as f:
            f.write(f"\n\ndef home():\n    return {self.home!r}\n")
        for name, value in (("user.name", "t"), ("user.email", "t@example.org"), ("commit.gpgsign", "false"), ("core.hooksPath", ".githooks")):
            self.git("config", name, value)
        self.git("remote", "add", "origin", os.path.join(self.base, "remote"))
        self.git("add", ".")
        self.git("commit", "-q", "--no-verify", "-m", "Start")
        self.git("push", "-q", "--no-verify", "origin", "main")

    def save(self, name, value):
        with open(os.path.join(self.meeting, name), "w", encoding="utf-8") as f:
            json.dump(value, f)

    def command(self, *args, folder=None, given=None, check=True):
        run = subprocess.run(args, cwd=folder or self.clone, env=clean_environment(), input=given, capture_output=True, text=True)
        if check and run.returncode:
            raise AssertionError(run.stderr)
        return run

    def git(self, *args, **more):
        return self.command("git", *args, **more)

    def write(self, path, data):
        full = os.path.join(self.clone, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())

    def commit(self, path, data, message="Change"):
        """A commit that got past the first hooks."""
        self.write(path, data)
        self.git("add", "-f", path)
        self.git("commit", "-q", "--no-verify", "-m", message)

    def assertStopped(self, run, *kinds):
        shown = run.stdout + run.stderr
        self.assertNotEqual(run.returncode, 0, shown)
        for kind in kinds:
            self.assertIn(kind, shown)
        for secret in SECRETS:
            self.assertNotIn(secret, shown.lower(), "the output shows what it found")

    def push(self, *refs):
        return self.git("push", "origin", *(refs or ["HEAD"]), check=False)

    def assertPushStops(self, *kinds, refs=()):
        before = self.command("git", "-C", os.path.join(self.base, "remote"), "for-each-ref").stdout
        self.assertStopped(self.push(*refs), *kinds)
        self.assertEqual(self.command("git", "-C", os.path.join(self.base, "remote"), "for-each-ref").stdout, before, "something was pushed")

    def assertPushPasses(self, *refs):
        run = self.push(*refs)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


class Push(Case):
    def test_ordinary_changes_pass(self):
        self.commit("notes.md", "録音の設定を、画面の右上から開けるようにします。\nよろしくお願いいたします。ありがとうございます。\n", "Open the settings from a gear")
        self.commit("a.swift", "let title = \"週次定例\"\n// 佐藤さんの鵺退治と、ロビンソン。 20260102 と 030405\n")
        self.git("tag", "-a", "v9.9.9", "-m", "Version 9.9.9")
        self.assertPushPasses("HEAD:refs/heads/kousaku-maron/settings", "v9.9.9")

    def test_quotes_stop_however_they_are_written(self):
        for text in (QUOTE, "青い倉庫 の 鍵は 来週 の火曜日 までに", "青い倉庫の鍵は来週の\n火曜日までに", "「青い倉庫の鍵は・・・来週の火曜日までに！」", "青い倉庫の鍵は\u200b来週の火曜日まで",
                     json.dumps({"x": QUOTE}), "青い倉庫の鍵は\\n来週の火曜日", "%E9%9D%92%E3%81%84倉庫の鍵は来週の火曜日", "ＴＨＥ ｌａｎｔｅｒｎｓ　on the North-Bridge need", "屋上の温室に新しい棚を二つ"):
            with self.subTest(text):
                self.commit("docs/a.md", f"はじめ\n{text}\n")
                self.assertPushStops("words said in a meeting", "docs/a.md:2")
                self.git("reset", "-q", "--hard", "origin/main")

    def test_titles_names_and_folder_names_stop(self):
        for text, kind in ((TITLE, "the title"), ("青葉計画第三回の相談", "the title"), ("高橋ナオ", "the name of a person"), ("robin.nakano@", "the name of a person"), ("Nakano, Robin", "the name of a person"),
                           ("高橋さんが言った", "a part of the name"), ("by Nakano.", "a part of the name"), ("鵺さん", "a part of the name"), (ID, "the folder name"), ("2026-01-02 03:04:05", "the folder name")):
            with self.subTest(text):
                self.commit("a.txt", text)
                self.assertPushStops(kind)
                self.git("reset", "-q", "--hard", "origin/main")

    def test_each_meeting_of_a_day_stops(self):
        for id in ("20260102-101112", "20260102-131415-2"):
            os.makedirs(os.path.join(self.data, "meetings", id))
        for text in (ID, "20260102-101112", "20260102-131415"):
            with self.subTest(text):
                self.commit("a.txt", text)
                self.assertPushStops("the folder name")
                self.git("reset", "-q", "--hard", "origin/main")

    def test_a_person_who_said_nothing_stops(self):
        self.save("participants.json", {"version": 1, "names": ["鵜飼 ツグミ"]})
        self.commit("a.txt", "鵜飼ツグミ")
        self.assertPushStops("the name of a person")

    def test_a_folder_of_the_app_stops(self):
        with open(os.path.join(self.data, "folders.json"), "w", encoding="utf-8") as f:
            json.dump({"version": 1, "folders": [{"id": "1", "name": "みどり商会"}], "meetings": {}}, f)
        self.commit("a.txt", "みどり商会の件")
        self.assertPushStops("a folder of meetings")

    def test_what_was_removed_again_stops(self):
        self.commit("a.txt", QUOTE)
        self.commit("a.txt", "clean")
        self.assertPushStops("words said in a meeting")

    def test_messages_branches_tags_and_paths_stop(self):
        self.commit("a.txt", "clean", f"Fix\n\n{QUOTE}")
        self.assertPushStops("message:3: words said in a meeting")
        self.git("reset", "-q", "--hard", "origin/main")
        self.commit("a.txt", "clean")
        self.assertPushStops("the name of the branch", refs=["HEAD:refs/heads/fix/青葉計画-第三回の相談"])
        self.git("tag", "-a", "v1", "-m", QUOTE)
        self.assertPushStops("the message of the tag", refs=["v1"])
        self.commit(f"docs/{TITLE}.txt", "clean")
        self.assertPushStops("a file whose path holds something")

    def test_a_merge_is_only_asked_for_what_it_adds(self):
        self.commit("a.txt", "one")
        self.assertPushPasses("HEAD:main")
        self.git("switch", "-q", "-c", "side", "HEAD~1")
        self.commit("b.txt", "two")
        self.git("merge", "-q", "--no-verify", "-m", "Merge main", "main")
        self.assertPushPasses()
        self.git("commit", "-q", "--amend", "--no-verify", "-m", "Merge")
        self.write("b.txt", QUOTE)
        self.git("add", "b.txt")
        self.git("commit", "-q", "--amend", "--no-verify", "-m", "Merge")
        self.assertPushStops("b.txt:1: words said in a meeting", refs=["+HEAD:side"])

    def test_words_that_main_has_already_are_ordinary(self):
        self.save("meeting.json", {"version": 1, "id": ID, "state": "done", "title": "週次定例"})
        self.commit("a.txt", "週次定例の画面")
        self.assertPushStops("the title")
        self.git("push", "-q", "--no-verify", "origin", "HEAD:main")
        self.commit("b.txt", "週次定例の一覧")
        self.assertPushPasses("HEAD:main")
        # A full name is never an ordinary word.
        self.commit("a.txt", "高橋 ナオ")
        self.git("push", "-q", "--no-verify", "origin", "HEAD:main")
        self.commit("b.txt", "高橋 ナオ")
        self.assertPushStops("the name of a person")

    def test_files_stop_by_name_and_by_content(self):
        for path, data, kind in (("notes.txt", RECORDING, "a recording"), ("a.md", PNG, "a picture"), ("shot.png", b"text", "a picture"), ("a.bin", b"PK\3\4" + bytes(9), "an archive"), ("a.dat", b"\0\1\2", "a binary file"),
                                 ("a.txt", "よ".encode("utf-16"), "a binary file"), ("x/transcript.json", "{}", "a file of a meeting folder"), ("20250101-000000/a.txt", "x", "a file of a meeting folder"),
                                 ("a.json", '{"segments": [{"text": "x", "start": 1}]}', "a transcript"), ("b.txt", '{"start":1,"end":2,"source":"ax"}\n{"sta', "who spoke"), ("a.html", b"data:image/png;base64," + b"A" * 80, "a picture inside")):
            with self.subTest(path):
                self.commit(path, data)
                self.assertPushStops(kind)
                self.git("reset", "-q", "--hard", "origin/main")

    def test_an_allowed_file_passes_and_another_version_of_it_stops(self):
        self.write("a.png", PNG)
        line = self.command("shasum", "-a", "256", "a.png").stdout
        with open(os.path.join(self.clone, "scripts/allowed-files.txt"), "a", encoding="utf-8") as f:
            f.write(line)
        self.commit("a.png", PNG)
        self.assertPushPasses()
        self.commit("b.png", PNG)
        self.assertPushStops("b.png: a picture")
        self.git("reset", "-q", "--hard", "HEAD~1")
        self.commit("a.png", PNG + b"1")
        self.assertPushStops("a.png: a picture")

    def test_numbers_of_real_meetings_stop(self):
        for text in (f"{REAL}で測ると、正しい名前は 91.5 % でした。", f"{ACTUAL}を使いました。正しい名前は 91% でした。", f"## {REAL}での結果\n\n- 正しい名前: 91 %", f"| | {FIRST} |\n|---|---|\n| 時間 | 12 分 |", f"On {CALL}s it took 4.2 seconds.",
                     f"{ACTUAL}で測りました。\n\n| 名前 | 91 % |", f"AMI では 80 %、{REAL}では 91 % でした。", f"// In a {CALL} one voice\n// was 77 % of a person."):
            with self.subTest(text):
                self.commit("a.md", text)
                self.assertPushStops("a number measured in a meeting")
                self.git("reset", "-q", "--hard", "origin/main")
        self.commit("a.md", "clean", f"Tune\n\n{REAL}では 91 % でした。")
        self.assertPushStops("message:3: a number measured in a meeting")

    def test_other_numbers_pass(self):
        self.commit("a.md", "合成音声で測ると、正しい名前は 91.5 % でした。\n\n本物の会議（AMI Corpus の4つ、英語）では 64〜97 % です。\n\n| 本物の会議 14 分（AMI IS1009a、4人） | 4.4 秒 |\n\n"
                            "本物の会議では、まだ測っていません。\n\n実際の会議の音声は 2026-12-22 に消しました。\n\n会議1つにフォルダ1つ。1会議1フォルダで 30 秒。\n\n0.2 秒ごとに読みます。\n")
        self.assertPushPasses()

    def test_meetings_that_cannot_be_read_stop_everything(self):
        self.commit("a.txt", "clean")
        path = os.path.join(self.meeting, "transcript.json")
        with open(path, encoding="utf-8") as f:
            whole = f.read()
        for broken in ("{", '{"version": 2, "segments": []}', '{"segments": [{"speaker": "me"}]}'):
            with open(path, "w", encoding="utf-8") as f:
                f.write(broken)
            self.assertPushStops("cannot be read")
        with open(path, "w", encoding="utf-8") as f:
            f.write(whole)
        for closed in (path, self.meeting, os.path.dirname(self.meeting)):
            os.chmod(closed, 0)
            self.addCleanup(os.chmod, closed, 0o700)
            self.assertPushStops("cannot be read")
            os.chmod(closed, 0o700)
        self.assertPushPasses()

    def test_without_meetings_it_says_so_and_goes_on(self):
        shutil.rmtree(self.data)
        self.commit("a.txt", QUOTE)
        run = self.push()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("keeps no meetings on this Mac", run.stderr)
        self.commit("a.png", PNG)
        self.assertPushStops("a picture")

    def test_the_first_hooks_stop_a_commit(self):
        self.write("a.txt", QUOTE)
        self.git("add", "a.txt")
        self.assertStopped(self.git("commit", "-m", "Change", check=False), "a.txt:1: words said in a meeting")
        self.write("a.txt", "clean")
        self.git("add", "a.txt")
        self.assertStopped(self.git("commit", "-m", TITLE, check=False), "message:1: the title")
        self.assertEqual(self.git("commit", "-m", "Change", check=False).returncode, 0)


class Claude(Case):
    def call(self, command, tool="Bash", **given):
        call = {"tool_name": tool, "tool_input": {"command": command, **given} if command is not None else given, "cwd": self.clone}
        return self.command(sys.executable, "scripts/check-leaks.py", "claude", given=json.dumps(call), check=False)

    def assertStops(self, command, *kinds):
        with self.subTest(command):
            run = self.call(command)
            self.assertEqual(run.returncode, 2, run.stderr)
            self.assertStopped(run, *kinds)

    def assertPasses(self, command):
        with self.subTest(command):
            run = self.call(command)
            self.assertEqual(run.returncode, 0, run.stderr)

    def test_posts_stop(self):
        self.write("body.md", f"## Why\n\n{QUOTE}\n")
        self.write("numbers.md", f"{REAL}では 91 % でした。")
        self.write("in.json", json.dumps({"body": QUOTE}))
        body = "words said in a meeting"
        for command in (f"gh pr create --title x --body '{QUOTE}'", "gh pr create --title x --body-file body.md", "gh pr edit 1 -F body.md", "gh pr comment 1 --body-file=body.md", f"gh issue create -t '{QUOTE}' -b x",
                        "gh release create v1 --notes-file body.md", "gh pr review 1 --comment -F body.md", "gh api repos/o/r/issues/1/comments -F body=@body.md", f"gh api repos/o/r/issues/1/comments -f body='{QUOTE}'",
                        "gh api -X PATCH repos/o/r/pulls/1 --input in.json", f"gh pr comment 1 --body \"$(cat <<'EOF'\n{QUOTE}\nEOF\n)\"", f"cat <<'EOF' | gh pr comment 1 --body-file -\n{QUOTE}\nEOF", "gh pr comment 1 --body \"$(cat body.md)\"",
                        f"cat > new.md <<'EOF'\n{QUOTE}\nEOF\ngh pr create -t x -F new.md", "cd /tmp && cd - ; cd " + self.clone + " && gh pr comment 1 -F body.md", "GH_PAGER= command gh pr comment 1 -F body.md", "bash -c 'gh pr comment 1 -F body.md'",
                        "gh gist create body.md", "for n in 1 2; do gh pr comment $n -F body.md; done", "f=body.md; gh pr comment 1 -F $f"):
            self.assertStops(command, body)
        self.assertStops(f"gh pr create --title '{TITLE}' --body x", "the title of a meeting")
        self.assertStops("gh pr comment 1 -F numbers.md", "a number measured in a meeting")
        self.write("a.zip", b"PK\3\4" + bytes(20))
        self.assertStops("gh release upload v1 a.zip", "an archive")

    def test_posts_that_cannot_be_seen_stop(self):
        self.write("body.md", "clean")
        for command in ("gh pr comment 1 --body \"$(./make-body)\"", "gh pr comment 1 --body \"$BODY\"", "./make-body | gh pr comment 1 -F -", "gh pr comment 1 -F missing.md", "./make-body > body.md && gh pr comment 1 -F body.md", "cat > new.md <<'A'\nclean\nA\nsed -i s/a/b/ new.md; gh pr comment 1 -F new.md",
                        "gh pr comment 1 --body \"$(cat body.md; ./more)\"", "gh pr comment 1 -b `./make-body`", "gh pr comment 1 -b 'open", "gh pr comment 1 -F <(./make-body)", "echo x | xargs gh pr comment 1 --body", "curl -X POST https://api.github.com/repos/o/r/issues/1/comments -d @body.md"):
            self.assertStops(command)

    def test_ways_around_the_hooks_stop(self):
        for command in ("git commit --no-verify -m x", "git commit -nm x", "git commit -anm x", "git push --no-verify", "git push --no-veri origin x", "git -C . push --no-verify", "true && git push --no-verify", "(git push --no-verify)", "sh -c 'git push --no-verify'",
                        "timeout 60 git push --no-verify", "git merge --no-verify x"):
            self.assertStops(command, "--no-verify")
        for command in ("git add -f a.wav", "git add --force a.wav", "git add -Af", "git stage -f x"):
            self.assertStops(command, "git add -f")
        for command in ("git config core.hooksPath /dev/null", "git config --unset core.hooksPath", "git config unset core.hooksPath", "git config set core.hookspath x", "git config --global core.hooksPath .githooks", "git -c core.hooksPath=/dev/null push",
                        "git -c CORE.HOOKSPATH= commit -m x", "git config --remove-section core"):
            self.assertStops(command, "hooksPath")
        for command in ("PII_DENYLIST=x git push", "export KIKITORI_DENYLIST=/dev/null", "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0= git push", "env GIT_CONFIG_PARAMETERS=x git push"):
            self.assertStops(command, "a variable of the environment")

    def test_a_push_without_hooks_stops(self):
        self.git("config", "--unset", "core.hooksPath")
        self.assertStops("git push", "does not run the hooks")
        self.assertStops("cd scripts && git commit -m x", "does not run the hooks")
        self.assertPasses("git config core.hooksPath .githooks")
        self.git("config", "core.hooksPath", ".githooks")
        os.remove(os.path.join(self.clone, ".githooks/pre-push"))
        self.assertStops("git push", "merge origin/main")

    def test_ordinary_commands_pass(self):
        self.write("body.md", "## Why\n\n録音の設定を開きやすくします。`--no-verify` は使いません。\n")
        for command in ("ls -la", "git status && git push -u origin HEAD", "git add -A && git commit -m \"$(cat <<'EOF'\nFix it's name\n\nNever use --no-verify or git add -f.\nEOF\n)\"", "git push -n origin x", "git log -n 3", "git add -- -f", "git config core.hooksPath",
                        "git config --get core.hooksPath", "gh pr create --title '設定を開きやすくする' --body-file body.md", "gh pr view 1 --json body -q .body", "gh api repos/o/r/pulls/1/comments", "gh api graphql -f query='query($n:Int!){x}' -F n=\"$N\"",
                        "gh pr merge 1 --auto --merge", "sed -i s/a/b/ body.md; cat body.md | head; gh pr merge 1 --auto", "PR=$(gh pr view --json number -q .number); gh pr comment $PR -F body.md", "gh pr checks 1 --watch", "grep -rn 'git push --no-verify' docs", "echo \"don't\" # it's", "cat > a.md <<EOF\n$HOME\nEOF",
                        "curl -s https://api.github.com/repos/o/r", f"grep '{QUOTE}' notes.txt"):
            self.assertPasses(command)

    def test_the_tools_of_an_mcp_server(self):
        self.assertStopped(self.call(None, "mcp__github__add_issue_comment", owner="o", body=QUOTE), "words said in a meeting")
        self.assertStopped(self.call(None, "mcp__github__push_files", files=[{"path": "a", "content": "clean"}]), "git push")
        self.assertEqual(self.call(None, "mcp__github__create_pull_request", title="設定", body="clean").returncode, 0)

    def test_anything_unexpected_stops(self):
        for given in ("", "{}", '{"tool_name": "Bash", "tool_input": []}'):
            self.assertEqual(self.command(sys.executable, "scripts/check-leaks.py", "claude", given=given, check=False).returncode, 2, given)


class Hooks(Case):
    def test_they_are_installed_in_this_repository_only(self):
        self.git("config", "--unset", "core.hooksPath")
        self.assertStopped(self.command("scripts/check-leaks.py", "hooks", check=False), "does not run the hooks")
        self.assertEqual(self.command("scripts/check-leaks.py", "hooks", "--install").returncode, 0)
        self.assertEqual(self.git("config", "--local", "core.hooksPath").stdout, ".githooks\n")
        self.git("worktree", "add", "-q", os.path.join(self.base, "second"))
        self.command("scripts/check-leaks.py", "hooks", folder=os.path.join(self.base, "second"))
        self.git("config", "core.hooksPath", "/dev/null")
        self.assertStopped(self.command("scripts/check-leaks.py", "hooks", "--install", check=False), "does not run the hooks")


if __name__ == "__main__":
    unittest.main()
