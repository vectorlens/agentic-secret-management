"""Runs the real command against the real server, with a fake 1Password and answers from a file."""
import json, os, shutil, subprocess, sys, tempfile, time, unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BIN = ROOT + "/.build/debug"
CLI = BIN + "/CLI"
KEY = "op://Development/Stripe key/credential"


class EndToEnd(unittest.TestCase):
    def setUp(self):
        # Short, since a socket's path may have at most 103 bytes.
        self.folder = tempfile.mkdtemp(dir="/tmp", prefix="kc")
        self.addCleanup(shutil.rmtree, self.folder)
        shutil.copy(ROOT + "/Tests/EndToEnd/fake-helper", self.folder + "/helper")
        self.put("agents", str(os.getpid()))
        self.put("answer", "")
        self.app = subprocess.Popen([BIN + "/TestApp", self.folder, CLI, self.folder + "/helper"])
        self.addCleanup(self.app.wait)
        self.addCleanup(self.app.terminate)
        end = time.time() + 10
        while not os.path.exists(self.folder + "/socket"):
            self.assertLess(time.time(), end, "the app did not start")
            time.sleep(0.02)
        self.env = {**os.environ, "KEYCHAPERONE_TEST_FOLDER": self.folder}

    def put(self, name, text):
        Path(self.folder, name).write_text(text)

    def questions(self):
        path = Path(self.folder, "questions")
        return path.read_text().splitlines() if path.exists() else []

    def journal(self):
        return [json.loads(line) for file in sorted(Path(self.folder, "journal").iterdir()) for line in file.read_text().splitlines()]

    def run_cli(self, *arguments, **options):
        return subprocess.run([CLI, *arguments], env=self.env, capture_output=True, text=True, timeout=30, **options)

    def shell(self, script):
        return subprocess.run(["/bin/bash", "-c", script], env={**self.env, "K": CLI}, capture_output=True, text=True, timeout=30)

    def test_names_and_outlines_need_no_approval(self):
        found = json.loads(self.run_cli("search", "stripe", "--json").stdout)
        self.assertEqual([(i["title"], i["reference"]) for i in found], [("Stripe key", "op://v1/i1")])
        shown = self.run_cli("show", "op://v1/i1")
        self.assertIn("op://v1/i1/credential", shown.stdout)
        self.assertNotIn("s3cret", shown.stdout)
        self.assertEqual(self.questions(), [])

    def test_run_passes_the_secret_and_hides_it(self):
        self.put("answer", "session")
        done = self.run_cli("run", f"--secret=KEY={KEY}", "--", "/bin/sh", "-c", 'echo "got $KEY"; echo "$KEY" >&2; test "$KEY" = s3cret-i1 && exit 7')
        self.assertEqual((done.returncode, done.stdout, done.stderr), (7, "got <concealed>\n", "<concealed>\n"))
        self.assertEqual(self.questions(), ["run|Development|Stripe key|sh"])
        self.assertEqual(self.run_cli("run", "--secret", f"KEY={KEY}", "--", "true").returncode, 0)
        self.assertEqual(len(self.questions()), 1, "the session's consent was not used")

    def test_env_file_and_one_question_for_several_items(self):
        self.put("answer", "once")
        self.put("env", f"A={KEY}\nB=op://Development/Registry token/credential\nC=plain\n")
        done = self.run_cli("run", "--env-file", self.folder + "/env", "--", "/bin/sh", "-c", 'test "$A$B$C" = s3cret-i1s3cret-i2plain')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.questions(), ["run|Development|Stripe key,Registry token|sh"])

    def test_read_goes_to_a_command_but_not_to_the_conversation(self):
        self.put("answer", "session")
        refused = self.run_cli("read", KEY)
        self.assertEqual((refused.returncode, refused.stdout), (1, ""))
        self.assertEqual(self.questions(), [])
        self.assertEqual(self.journal()[-1]["outcome"], "stopped")
        self.assertEqual(self.shell(f'"$K" read "{KEY}" | wc -c').stdout.strip(), str(len("s3cret-i1")))
        self.assertEqual(self.shell(f'v="$("$K" read "{KEY}")"; test "$v" = s3cret-i1 && echo same').stdout, "same\n")

    def test_request_covers_later_uses(self):
        self.put("answer", "session")
        self.assertEqual(self.run_cli("request", "op://v1/i1", "op://v2/h1").returncode, 0)
        self.assertEqual(self.run_cli("run", "--secret", "A=op://Home/Bank/x", "--", "true").returncode, 0)
        self.assertEqual(self.questions(), ["access|Development,Home|Stripe key,Bank|"])

    def test_refusal_and_silence_give_nothing(self):
        self.put("answer", "no")
        for _ in range(2):
            done = self.run_cli("run", "--secret", f"A={KEY}", "--", "touch", self.folder + "/ran")
            self.assertEqual(done.returncode, 1)
        self.assertEqual(len(self.questions()), 1)
        self.put("answer", "")
        self.assertIn("Nobody answered", self.run_cli("request", "op://v2/h1").stderr)
        self.assertFalse(os.path.exists(self.folder + "/ran"))
        self.assertEqual([e["outcome"] for e in self.journal()], ["denied", "denied", "unanswered"])

    def test_only_agents_and_only_our_command(self):
        self.put("agents", "")
        self.assertIn("supported AI agent", self.run_cli("search", "stripe").stderr)
        self.put("agents", str(os.getpid()))
        import socket
        with socket.socket(socket.AF_UNIX) as stranger:
            stranger.connect(self.folder + "/socket")
            self.assertIn(b"not the keychaperone", stranger.recv(4096))

    def test_helper_failures_do_not_last(self):
        self.put("mode", "crash")
        self.assertIn("helper stopped", self.run_cli("search", "stripe").stderr)
        self.assertEqual(self.run_cli("search", "stripe").returncode, 0)
        self.put("mode", "hang")
        self.assertIn("in time", self.run_cli("show", "op://v1/i1").stderr)
        self.assertEqual(self.run_cli("show", "op://v1/i1").returncode, 0)

    def test_missing_field_starts_nothing(self):
        self.put("answer", "session")
        done = self.run_cli("run", "--secret", "A=op://v1/i1/nope", "--", "touch", self.folder + "/ran")
        self.assertIn("no such field", done.stderr)
        self.assertFalse(os.path.exists(self.folder + "/ran"))
        self.assertEqual(self.journal()[-1]["outcome"], "failed")

    def test_many_at_once_ask_once(self):
        self.put("answer", "session")
        with ThreadPoolExecutor(12) as pool:
            codes = list(pool.map(lambda _: self.run_cli("run", "--secret", f"A={KEY}", "--", "true").returncode, range(12)))
        self.assertEqual(codes, [0] * 12)
        self.assertEqual(len(self.questions()), 1)

    def test_journal_holds_no_values_and_is_private(self):
        self.put("answer", "session")
        self.run_cli("run", "--secret", f"A={KEY}", "--", "true")
        self.assertNotIn("s3cret", json.dumps(self.journal()))
        folder = self.folder + "/journal"
        for path in [f"{folder}/{os.listdir(folder)[0]}", self.folder + "/socket"]:
            self.assertEqual(os.stat(path).st_mode & 0o077, 0)


if __name__ == "__main__":
    unittest.main()
