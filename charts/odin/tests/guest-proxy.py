"""An installation for the test of the guest's proxy: it writes down every request and answers all of them with 200. A model call
gets a stream, whose second part comes once the file `go` exists: tests/guest-proxy.py <port> <certificate> <key> <folder>"""
import http.server, json, pathlib, ssl, sys, time

port, certificate, key, folder = int(sys.argv[1]), sys.argv[2], sys.argv[3], pathlib.Path(sys.argv[4])


class Installation(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def part(self, data):
        self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
        self.wfile.flush()

    def answer(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        headers = [[name.lower(), value] for name, value in self.headers.items()]
        with open(folder / "seen", "a") as f:
            f.write(json.dumps({"method": self.command, "path": self.path, "headers": headers, "body": body}) + "\n")
        self.send_response(200)
        if "chat" not in self.path:
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"{}")
            return
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        self.part(b"data: one\n\n")
        until = time.time() + 20
        while not (folder / "go").exists() and time.time() < until:
            time.sleep(0.05)
        self.part(b"data: two\n\n")
        self.wfile.write(b"0\r\n\r\n")

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = answer


server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Installation)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(certificate, key)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
