"""Runs the real command against the real server, with a fake 1Password and answers from a file."""
import json, os, shutil, subprocess, sys, tempfile, time, unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BIN = ROOT + "/.build/debug"
CLI = BIN + "/CLI"
KEY = "op://Development/Stripe key/credential"


CURRENT = {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": {}}


class McpClient:
    def __init__(self, env, command=CLI):
        self.process = subprocess.Popen([command, "mcp"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        self.last = 0

    def send(self, method, params=None, **more):
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "method": method, "params": params or {}, **more}) + "\n")

    def receive(self): return json.loads(self.process.stdout.readline())

    def ask(self, method, params=None):
        self.last += 1
        self.send(method, params, id=self.last)
        answer = self.receive()
        assert answer["id"] == self.last, answer
        return answer

    def call(self, tool, **arguments):
        result = self.ask("tools/call", {"name": tool, "arguments": arguments, "_meta": CURRENT})["result"]
        return result["isError"], result["content"][0]["text"]

    def close(self):
        self.process.stdin.close()
        self.process.stdout.close()
        return self.process.wait(5)


class EndToEnd(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # The first start of the system's Python, which runs the stand-in helper, can take many seconds.
        subprocess.run(["/usr/bin/python3", "-c", ""], check=True)

    def setUp(self):
        # Short, since a socket's path may have at most 103 bytes.
        self.folder = tempfile.mkdtemp(dir="/tmp", prefix="kc")
        self.addCleanup(shutil.rmtree, self.folder)
        shutil.copy(ROOT + "/Tests/EndToEnd/fake-helper", self.folder + "/helper")
        self.put("agents", str(os.getpid()))
        self.put("answer", "")
        if "stranger" in self._testMethodName: self.put("strangers", "")
        if "silent_helper" in self._testMethodName: self.put("patience", "10")
        self.app = subprocess.Popen([BIN + "/TestApp", self.folder, CLI, self.folder + "/helper"])
        self.addCleanup(self.app.wait)
        self.addCleanup(self.app.terminate)
        end = time.time() + 10
        while not os.path.exists(self.folder + "/socket"):
            self.assertLess(time.time(), end, "the app did not start")
            time.sleep(0.02)
        self.env = {**os.environ, "SECRETS_TEST_FOLDER": self.folder}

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
            self.assertIn(b"not the agentic-secret-management", stranger.recv(4096))

    def test_a_stranger_gets_nothing_not_even_names(self):
        self.put("answer", "session")
        for arguments in (["search", "stripe"], ["show", "op://v1/i1"], ["request", "op://v1/i1"], ["run", "--secret", f"A={KEY}", "--", "touch", self.folder + "/ran"]):
            done = self.run_cli(*arguments)
            self.assertEqual((done.returncode, done.stdout), (1, ""), arguments)
            self.assertIn("is not connected", done.stderr)
        failed, said = self.mcp().call("login", url="https://example.com/login", reason="x")
        self.assertTrue(failed)
        self.assertIn("Only the person can connect it", said)
        self.assertEqual(self.questions(), [])
        self.assertFalse(os.path.exists(self.folder + "/ran"))
        self.assertEqual({(e["outcome"], e["note"]) for e in self.journal()}, {("stopped", "not connected")})

    def test_disconnecting_wins_over_an_approval_and_lasts(self):
        self.put("answer", "disconnect")
        run = lambda: self.run_cli("run", "--secret", f"A={KEY}", "--", "touch", self.folder + "/ran")
        for _ in range(2): self.assertIn("is not connected", run().stderr)
        self.assertEqual(len(self.questions()), 1)
        # Connected again, with the same agent process: it has to ask again.
        self.put("answer", "no")
        end = time.time() + 10
        while "is not connected" in (said := run().stderr): self.assertLess(time.time(), end, said)
        self.assertIn("said no", said)
        self.assertEqual(len(self.questions()), 2)
        self.assertFalse(os.path.exists(self.folder + "/ran"))

    def test_helper_failures_do_not_last(self):
        self.put("mode", "crash")
        self.assertIn("helper stopped", self.run_cli("search", "stripe").stderr)
        self.assertEqual(self.run_cli("search", "stripe").returncode, 0)

    def test_a_silent_helper_is_not_waited_for_without_end(self):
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

    def test_a_doubtful_request_is_shown_with_a_warning(self):
        self.put("answer", "once")
        self.put("reviewer", """#!/bin/sh\ncat > /dev/null\necho '{"result":"{\\\\"warn\\\\":true,\\\\"why\\\\":\\\\"Not for this task\\\\"}"}'\n""")
        os.chmod(self.folder + "/reviewer", 0o700)
        self.assertEqual(self.run_cli("run", "--secret", "KEY=op://v1/i1/password", "--", "true").returncode, 0)
        self.assertTrue(self.questions()[-1].endswith("|warning: Not for this task"), self.questions())
        self.assertEqual((self.journal()[-1]["outcome"], self.journal()[-1]["note"]), ("approved", "shown with a warning"))

    def test_journal_holds_no_values_and_is_private(self):
        self.put("answer", "session")
        self.run_cli("run", "--secret", f"A={KEY}", "--", "true")
        self.assertNotIn("s3cret", json.dumps(self.journal()))
        folder = self.folder + "/journal"
        for path in [f"{folder}/{os.listdir(folder)[0]}", self.folder + "/socket"]:
            self.assertEqual(os.stat(path).st_mode & 0o077, 0)

    def mcp(self):
        client = McpClient(self.env)
        self.addCleanup(client.close)
        return client

    def test_mcp_opens_with_the_current_and_an_older_version(self):
        new = self.mcp()
        found = new.ask("server/discover", {"_meta": CURRENT})["result"]
        self.assertEqual((found["supportedVersions"], found["resultType"]), (["2026-07-28"], "complete"))
        listed = new.ask("tools/list", {"_meta": CURRENT})["result"]
        self.assertEqual([t["name"] for t in listed["tools"]], [
            "search_items", "show_item", "request_access", "change_item",
            "login", "confirm_identity", "create_account", "save_secret", "enable_two_factor", "save_recovery_codes", "confirm_account", "wait"])
        self.assertGreaterEqual(listed["ttlMs"], 0)
        refused = new.ask("tools/list", {"_meta": {**CURRENT, "io.modelcontextprotocol/protocolVersion": "2099-01-01"}})
        self.assertEqual((refused["error"]["code"], refused["error"]["data"]["supported"]), (-32022, ["2026-07-28"]))

        old = self.mcp()
        self.assertIn("error", old.ask("server/discover"))
        hello = old.ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}})
        self.assertEqual(hello["result"]["protocolVersion"], "2025-06-18")
        old.send("notifications/initialized")
        self.assertEqual(old.ask("ping")["result"], {})
        self.assertNotIn("resultType", old.ask("tools/list")["result"])
        self.assertEqual(old.ask("nonsense")["error"]["code"], -32601)

    def test_mcp_access_is_used_by_the_command_it_names(self):
        self.put("answer", "session")
        client = self.mcp()
        failed, found = client.call("search_items", query="stripe")
        self.assertFalse(failed)
        self.assertIn("op://v1/i1", found)
        failed, granted = client.call("request_access", items=["op://v1/i1", "op://v2/h1"], reason="Test the\npayments")
        self.assertFalse(failed)
        self.assertIn("op://v1/i1/credential", granted)
        self.assertNotIn("s3cret", granted)
        self.assertEqual(self.journal()[-1]["caller"]["step"], "Test the payments")
        command = next(line for line in granted.splitlines() if " run --secret " in line)
        command = command.replace("<reference>", "op://v1/i1/credential").replace("<command>", "/usr/bin/env")
        done = self.shell(command)
        self.assertIn("NAME=<concealed>", done.stdout)
        self.assertEqual(len(self.questions()), 1)

    def test_an_item_is_changed_only_as_shown_and_agreed(self):
        client = self.mcp()
        change = lambda **more: client.call("change_item", item="Registry token", reason="Out of date", **more)
        saved = lambda: [json.loads(line) for line in open(self.folder + "/saved")] if os.path.exists(self.folder + "/saved") else []
        fields = [{"field": "username", "value": "bob"}, {"field": "Plan", "value": "Team"}]
        self.put("site", "no")
        self.assertIn("said no", change(fields=fields)[1])
        for wrong in ({}, {"fields": [{"field": "a", "value": "b\u202ec"}]}, {"fields": [{"field": "a", "value": "x" * 201}]}, {"add_website": "http://example.com"}):
            self.assertTrue(change(**wrong)[0], wrong)
        self.assertEqual((saved(), len(self.questions())), ([], 1))
        self.put("site", "suggested")
        failed, said = change(fields=fields, title="Registry", add_website="https://login.example.com/start?x=1")
        self.assertFalse(failed, said)
        self.assertIn('was: Optional("alice")', self.questions()[-1])
        self.assertIn('newWebsite("login.example.com")', self.questions()[-1])
        self.assertEqual([(s["method"], s["edit"]) for s in saved()], [("editItem", {"title": "Registry", "website": "https://login.example.com", "fields": [
            {"label": "username", "value": "bob", "was": "alice"}, {"label": "Plan", "value": "Team"}]})])
        entry = self.journal()[-1]
        self.assertEqual((entry["action"], entry["outcome"]), ("changeItem", "approved"))
        self.assertNotIn("bob", json.dumps(entry))

    def test_mcp_errors_are_words_for_the_agent(self):
        self.put("answer", "no")
        client = self.mcp()
        failed, said = client.call("request_access", items=["Bank"], reason="x")
        self.assertTrue(failed)
        self.assertIn("said no", said)
        for tool, arguments in [("search_items", {}), ("show_item", {"item": 5}), ("request_access", {"items": ["Bank", 5]})]:
            self.assertTrue(client.call(tool, **arguments)[0])
        self.assertEqual(client.ask("tools/call", {"name": "read_secret", "_meta": CURRENT})["error"]["code"], -32602)
        client.process.stdin.write("not json\n")
        self.assertEqual(client.receive()["error"]["code"], -32700)

    def test_mcp_cancelling_closes_the_window_and_others_go_on(self):
        client = self.mcp()
        client.send("tools/call", {"name": "request_access", "arguments": {"items": ["Bank"], "reason": "x"}, "_meta": CURRENT}, id="slow")
        end = time.time() + 5
        while not self.questions() and time.time() < end: time.sleep(0.02)
        self.assertFalse(client.call("search_items", query="stripe")[0], "a search waited for the window")
        client.send("notifications/cancelled", {"requestId": "slow"})
        # Sooner than the window would close by itself, and without an answer to the cancelled call.
        self.put("answer", "session")
        started = time.time()
        self.assertFalse(client.call("request_access", items=["Registry token"], reason="x")[0])
        self.assertLess(time.time() - started, 1.5)

    def test_a_sandbox_is_named_as_the_reason(self):
        done = subprocess.run(["sandbox-exec", "-p", "(version 1)(allow default)(deny network*)", CLI, "search", "x"], env=self.env, capture_output=True, text=True)
        self.assertIn("outside the sandbox", done.stderr)

    def test_an_app_that_is_not_set_up_is_named_as_the_reason(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as empty:
            for settings, reason in ((None, "not set up yet"), ("{}", "not set up yet"), ('{"account":"Acme"}', "is not running")):
                if settings: Path(empty, "settings.json").write_text(settings)
                done = subprocess.run([CLI, "search", "x"], env={**self.env, "SECRETS_TEST_FOLDER": empty}, capture_output=True, text=True, timeout=30)
                self.assertIn(reason, done.stderr)

    def test_mcp_goes_on_as_the_new_version_after_an_update(self):
        installed, new = self.folder + "/command", self.folder + "/new"
        shutil.copy(CLI, new)
        shutil.copy(CLI, installed)
        # Another version: the app answers only the one it came with.
        subprocess.run(["codesign", "--force", "--sign", "-", "--identifier", "earlier", installed], check=True, capture_output=True)
        client = McpClient(self.env, installed)
        self.addCleanup(client.close)
        failed, said = client.call("search_items", query="stripe")
        self.assertTrue(failed)
        self.assertIn("just updated", said)
        os.rename(new, installed)
        # Two at once, in one write, and a third cut in half: none may get lost.
        call = lambda id, word: json.dumps({"jsonrpc": "2.0", "id": id, "method": "tools/call", "params": {
            "name": "search_items", "arguments": {"query": word}, "_meta": CURRENT}})
        third = call("c", "stripe")
        client.process.stdin.write(call("a", "stripe") + "\n" + call("b", "bank") + "\n" + third[:40])
        client.process.stdin.flush()
        answers = {answer["id"]: answer["result"] for answer in (client.receive(), client.receive())}
        client.process.stdin.write(third[40:] + "\n")
        answers["c"] = client.receive()["result"]
        self.assertEqual({id: answer["isError"] for id, answer in answers.items()}, {"a": False, "b": False, "c": False})
        self.assertIn("op://v1/i1", answers["a"]["content"][0]["text"])
        self.assertEqual(client.close(), 0)

    def test_mcp_ends_with_its_client(self):
        client = McpClient(self.env)
        client.send("tools/call", {"name": "request_access", "arguments": {"items": ["Bank"], "reason": "x"}, "_meta": CURRENT}, id=1)
        self.assertEqual(client.close(), 0)


if __name__ == "__main__":
    unittest.main()
