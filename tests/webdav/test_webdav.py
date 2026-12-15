"""Run python3 tests/webdav/test_webdav.py with libcurl on PKG_CONFIG_PATH.

To exercise a prebuilt client sharing the host's filesystem and loopback,
set AETHER_WEBDAV_TEST_CLIENT to e.g. "xcrun simctl spawn <udid> /path/to/client".
"""
import base64
from http.server import BaseHTTPRequestHandler
from socketserver import ThreadingTCPServer
from pathlib import Path
import os
import shlex
import ssl
import subprocess
import tempfile
import threading
import unittest
from urllib.parse import quote, urlsplit


SOURCE = Path(__file__).resolve().parents[2] / "bridge/godot_extension/src"
DIRECTORY = "nested/存档 #100%"
KEY = "a" * 64
ARCHIVE = "/dav%20root/" + quote(DIRECTORY) + "/" + KEY + ".zip"
AUTH = "Basic " + base64.b64encode(b"alice:example").decode()


class WebDAV(BaseHTTPRequestHandler):
    def handle(self):
        try:
            super().handle()
        except ConnectionResetError:
            pass  # Intentional TLS rejection or cancellation.

    def log_message(self, *args):
        pass

    def reply(self, status, data=b"", *, length=None):
        self.send_response(status)
        self.send_header("Content-Length", str(len(data) if length is None else length))
        self.end_headers()
        self.wfile.write(data)

    def do_MKCOL(self):
        if self.headers.get("Authorization") != AUTH:
            return self.reply(401)
        exists = self.path in self.server.collections
        self.server.collections.add(self.path)
        self.reply(405 if exists else 201)

    def do_PUT(self):
        if self.server.fault == "occupied":
            self.server.files[self.path] = b"someone else"
        if self.headers.get("If-None-Match") != "*" or self.path in self.server.files:
            return self.reply(412)
        length = int(self.headers["Content-Length"])
        if self.server.fault == "interrupt_put":
            self.server.files[self.path] = self.rfile.read(length // 2)
            return  # Drop the connection without returning a response.
        self.server.files[self.path] = self.rfile.read(length)
        self.reply(201)

    def do_GET(self):
        if self.headers.get("Authorization") != AUTH:
            return self.reply(401)
        if self.path not in self.server.files:
            return self.reply(404)
        data = self.server.files[self.path]
        if self.server.fault == "cancel" and self.server.resume.wait(5):
            return
        if self.server.fault == "interrupt_get":
            return self.reply(200, data[:-1], length=len(data))
        if self.server.fault == "oversize":
            return self.reply(200, length=2**30 + 1)
        if self.server.fault == "corrupt":
            return self.reply(200, data[:-1] + b"!")
        if self.server.fault == "truncate":
            return self.reply(200, data[:-1])
        if self.server.fault == "redirect":
            self.send_response(302)
            self.send_header("Location", self.path + "?other")
            self.end_headers()
            return
        self.reply(200, data)

    def do_MOVE(self):
        target = urlsplit(self.headers["Destination"]).path
        if self.server.fault == "move_failed":
            return self.reply(507)
        if self.headers["Overwrite"] == "F" and target in self.server.files:
            return self.reply(412)
        self.server.files[target] = self.server.files.pop(self.path)
        self.reply(204)

    def do_DELETE(self):
        self.server.files.pop(self.path, None)
        self.reply(204)


class TestWebDAV(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        root = Path(folder.name)
        cls.path = root / "本机.zip"
        cls.cert = root / "cert.pem"
        key = root / "key.pem"
        cls.command = shlex.split(os.getenv("AETHER_WEBDAV_TEST_CLIENT", ""))
        if not cls.command:
            cls.command = [root / "client"]
            flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libcurl"], text=True)
            subprocess.run([*shlex.split(os.getenv("CXX", "c++")), "-std=c++17", "-pthread", "-I", SOURCE,
                            SOURCE / "webdav_client.cpp", Path(__file__).with_name("client.cpp"),
                            "-o", cls.command[0], *shlex.split(flags)], check=True)
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                        "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
                        "-out", cls.cert, "-keyout", key], check=True, stderr=subprocess.PIPE)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(cls.cert, key)
        cls.server = ThreadingTCPServer(("127.0.0.1", 0), WebDAV)
        cls.server.socket = ctx.wrap_socket(cls.server.socket, server_side=True)
        cls.url = f"https://127.0.0.1:{cls.server.server_address[1]}/dav%20root/"
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.server.server_close)
        cls.addClassCleanup(cls.server.shutdown)

    def setUp(self):
        self.server.files = {}
        self.server.collections = set()
        self.server.fault = ""
        self.path.unlink(missing_ok=True)

    def call(self, action, *, password="example", server=None, directory=DIRECTORY, trusted=True):
        return subprocess.check_output(
            [*self.command, action, server or self.url, directory, password, KEY, self.path,
             self.cert if trusted else ""], text=True, timeout=10,
            env=dict(os.environ, NO_PROXY="127.0.0.1", no_proxy="127.0.0.1"))

    def test_round_trip(self):
        data = bytes(range(256)) * 1000
        self.server.files[ARCHIVE] = b"previous"
        self.assertEqual(self.call("test"), "")
        self.assertEqual(self.server.files, {ARCHIVE: b"previous"})
        self.assertEqual(self.server.collections, {"/dav%20root/nested/", ARCHIVE.rsplit("/", 1)[0] + "/"})
        self.path.write_bytes(data)
        self.assertEqual(self.call("upload"), "")
        self.assertEqual(self.server.files, {ARCHIVE: data})
        self.path.unlink()
        self.assertEqual(self.call("download"), "")
        self.assertEqual(self.path.read_bytes(), data)

    def test_rejected_configuration_and_authentication(self):
        for url in (self.url.replace("https:", "http:"), self.url.replace("//", "//alice@"),
                    self.url + "?target=home", self.url + "#archive", self.url + "\r\nX: test"):
            self.assertEqual(self.call("test", server=url), "webdav_config")
        for name in ("../x", "/foreign", "x//y", "x/.."):
            self.assertEqual(self.call("test", directory=name), "webdav_config")
        self.assertEqual(self.call("test", trusted=False), "webdav_network")
        self.assertEqual(self.call("test", password="wrong"), "webdav_auth")
        self.assertEqual(self.call("download"), "webdav_missing")
        self.assertEqual(self.server.files, {})
        self.assertFalse(self.path.exists())

    def test_failed_publish_preserves_previous_archive(self):
        self.server.files[ARCHIVE] = b"previous"
        self.path.write_bytes(b"new archive")
        for fault in ("interrupt_put", "interrupt_get", "truncate", "corrupt", "move_failed"):
            with self.subTest(fault=fault):
                self.server.fault = fault
                error = "webdav_verify" if fault in ("corrupt", "truncate") else "webdav_network"
                self.assertEqual(self.call("upload"), error)
                self.assertEqual(self.server.files, {ARCHIVE: b"previous"})

    def test_staging_conflict_does_not_delete_another_object(self):
        self.server.fault = "occupied"
        self.path.write_bytes(b"new archive")
        self.assertEqual(self.call("upload"), "webdav_network")
        self.assertEqual(list(self.server.files.values()), [b"someone else"])

    def test_cancel_interrupts_an_active_request(self):
        self.server.files[ARCHIVE] = b"previous"
        self.server.resume = threading.Event()
        self.server.fault = "cancel"
        try:
            self.assertEqual(self.call("cancel"), "webdav_network")
            self.assertFalse(self.path.exists())
        finally:
            self.server.resume.set()

    def test_cancel_during_verification_removes_staging_file(self):
        self.server.files[ARCHIVE] = b"previous"
        self.server.resume = threading.Event()
        self.server.fault = "cancel"
        self.path.write_bytes(b"new archive")
        try:
            self.assertEqual(self.call("cancel_upload"), "webdav_network")
            self.assertEqual(self.server.files, {ARCHIVE: b"previous"})
        finally:
            self.server.resume.set()

    def test_incomplete_download_is_discarded(self):
        self.server.files[ARCHIVE] = b"previous"
        for fault in ("interrupt_get", "redirect", "oversize"):
            with self.subTest(fault=fault):
                self.server.fault = fault
                self.assertEqual(self.call("download"),
                                 "too_large" if fault == "oversize" else "webdav_network")
                self.assertFalse(self.path.exists())
                self.assertEqual(self.server.files, {ARCHIVE: b"previous"})


if __name__ == "__main__":
    unittest.main()
