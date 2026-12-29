#!/usr/bin/env python3
"""The agent's token counting, against a stand-in llama.cpp server."""
import http.server
import importlib.util
import json
import os
import threading
import unittest

path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../src/agent/auspex-agent.py")
spec = importlib.util.spec_from_file_location("agent", path)
agent = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agent)


class Fake(http.server.BaseHTTPRequestHandler):
    slots, metrics = [], None

    def do_GET(self):
        body = json.dumps(Fake.slots) if self.path == "/slots" else Fake.metrics if self.path == "/metrics" else None
        self.send_response(200 if body is not None else 501)
        self.end_headers()
        self.wfile.write((body or "{}").encode())

    def log_message(self, *args):
        pass


def slot(task, read, written, busy=True, number=0):
    return {"id": number, "id_task": task, "is_processing": busy, "n_prompt_tokens_processed": read,
            "prompt": "SECRET PROMPT", "next_token": [{"n_decoded": written}]}


def metrics(read, written, read_s, write_s):
    return ("# HELP x\nllamacpp:prompt_tokens_total %s\nllamacpp:tokens_predicted_total %s\n"
            "llamacpp:prompt_seconds_total %s\nllamacpp:tokens_predicted_seconds_total %s\n" % (read, written, read_s, write_s))


class Tokens(unittest.TestCase):
    def setUp(self):
        Fake.slots, Fake.metrics = [{"id": 0, "is_processing": False}], None
        self.http = http.server.HTTPServer(("127.0.0.1", 0), Fake)
        threading.Thread(target=self.http.serve_forever, daemon=True).start()
        self.clock = 100.0
        self.real = agent.time.monotonic
        agent.time = type("Clock", (), {"monotonic": staticmethod(lambda: self.clock), "sleep": staticmethod(lambda s: None)})
        self.server = agent.ModelServer(self.http.server_port, "m")

    def tearDown(self):
        import time
        agent.time = time
        self.http.shutdown()
        self.http.server_close()

    def step(self, slots, seconds=1.0, totals=None):
        self.clock += seconds
        Fake.slots, Fake.metrics = slots, totals
        self.assertTrue(self.server.poll())
        return self.server.take()

    def test_counts_a_running_request(self):
        self.step([slot(None, 0, 0, False)])
        self.assertEqual(self.step([slot(7, 1800, 0)]), (True, [1800, 0], [1800, 0, 1, 0]))
        self.assertEqual(self.step([slot(7, 2000, 40)], 2.0), (True, [100, 20], [200, 40, 2, 2]))
        # The last tokens, seen once it's over, then nothing more.
        self.assertEqual(self.step([slot(7, 2000, 55, False)])[2], [0, 15, 0, 1])
        self.assertEqual(self.step([slot(7, 2000, 55, False)]), (True, [0, 0], [0, 0, 0, 0]))
        # A new request starts from zero, in two slots at once.
        self.assertEqual(self.step([slot(8, 10, 5), slot(9, 20, 6, number=1)])[2], [30, 11, 1, 1])

    def test_ignores_what_ran_before_it_looked(self):
        self.assertEqual(self.step([slot(3, 5000, 900)])[2], [0, 0, 0, 0])
        self.assertEqual(self.step([slot(3, 5000, 950)])[2], [0, 50, 0, 1])

    def test_metrics_settle_the_count(self):
        idle = [slot(1, 0, 0, False)]
        self.step(idle, totals=metrics(1000, 500, 1, 10))
        # Started and finished between two looks: only the totals know, and
        # they know its exact speed.
        ok, live, new = self.step(idle, totals=metrics(1200, 530, 1.1, 10.5))
        self.assertEqual([round(v, 3) for v in new], [200, 30, 0.1, 0.5])
        self.assertEqual([round(v) for v in live], [2000, 60])
        # Seen running, then settled: the sum is the server's, not double.
        total = [0] * 4
        for slots, m in (([slot(2, 300, 10)], metrics(1500, 530, 1.4, 10.5)), ([slot(2, 300, 60)], metrics(1500, 530, 1.4, 10.5)),
                         ([slot(2, 300, 64, False)], metrics(1500, 594, 1.4, 11.8))):
            total = [a + b for a, b in zip(total, self.step(slots, totals=m)[2])]
        self.assertEqual([round(v, 3) for v in total[:2]], [300, 64])

    def test_refusals_and_nonsense(self):
        self.step([slot(1, 0, 0)])
        self.assertFalse(self.server.has_metrics)
        self.step([slot(1, "x", -5), {"id": 2, "next_token": []}, 5, slot(1, float("1e300"), True, number=3)])
        Fake.slots = {"error": "no"}
        self.assertFalse(self.server.poll())

    def test_only_numbers_leave_the_host(self):
        meter = agent.TokenMeter.__new__(agent.TokenMeter)
        meter.servers = {}
        self.assertIsNone(meter.sample())
        meter.servers = {1: self.server}
        self.assertIsNone(meter.sample())
        self.step([slot(1, 5, 5)])
        self.step([slot(1, 50, 9)])
        self.server.poll()
        out = meter.sample()
        self.assertNotIn("SECRET", json.dumps(out))
        self.assertEqual(sorted(out), ["model", "read_s", "read_tok", "read_tps", "servers", "write_s", "write_tok", "write_tps"])


class Finding(unittest.TestCase):
    def find(self, *commands):
        files = {"/proc/%d/cmdline" % (i + 1): "\0".join(c) for i, c in enumerate(commands)}
        real, agent.read, agent.glob = (agent.read, agent.glob), lambda p, d=None: files.get(p, d), type("G", (), {"glob": staticmethod(lambda p: list(files))})
        try:
            return agent.model_servers()
        finally:
            agent.read, agent.glob = real

    def test_finds_llama_servers(self):
        found = self.find(["/opt/llama-server", "-m", "/x/Big.gguf", "--port", "8018", "--alias", "big,other"],
                          ["llama-server", "--port=9000", "-m", "/x/Small.gguf"], ["llama-server"],
                          ["bash", "-c", "llama-server --port 1"])
        self.assertEqual(found, {1: (8018, "big"), 2: (9000, "Small.gguf"), 3: (8080, "")})

    def test_leaves_these_alone(self):
        self.assertEqual(self.find(["llama-server", "--sleep-idle-seconds", "60"], ["llama-server", "--host", "10.0.0.9"],
                                   ["llama-server", "--port", "http://x"], ["llama-server", "--port", "0"]), {})


if __name__ == "__main__":
    unittest.main()
