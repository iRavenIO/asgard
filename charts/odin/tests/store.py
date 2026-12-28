"""A small object store for the tests: put, get, head, delete and list of one bucket, kept as files. No signature check."""
import os, sys, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = sys.argv[2]


def fault(name, once=False):
    """A test makes a file of this name beside the store's folder to ask for a fault; its text is a number."""
    path = os.path.join(os.path.dirname(ROOT), name)
    try:
        with open(path) as f:
            number = int(f.read() or 1)
        if once:
            os.remove(path)
        return number
    except OSError:
        return 0


def hold():
    """Until a test makes the file "go" beside the store's folder."""
    while not os.path.exists(os.path.join(os.path.dirname(ROOT), "go")):
        time.sleep(0.1)


def denied(key):
    """A file "deny" beside the store's folder holds the end of a key that the store lists but does not give."""
    try:
        with open(os.path.join(os.path.dirname(ROOT), "deny")) as f:
            return key.endswith(f.read().strip())
    except OSError:
        return False


class Store(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def parts(self):
        url = urllib.parse.urlsplit(self.path)
        return urllib.parse.unquote(url.path).lstrip("/"), dict(urllib.parse.parse_qsl(url.query))

    def answer(self, status, body=b""):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        path, query = self.parts()
        if fault("garbage"):
            return self.answer(200, b"ok")
        bucket, _, key = path.partition("/")
        base = os.path.join(ROOT, bucket)
        if not os.path.isdir(base):
            return self.answer(404, b"<Code>NoSuchBucket</Code>")
        if "list-type" in query:
            keys = sorted(os.path.relpath(os.path.join(d, f), base) for d, _, fs in os.walk(base) for f in fs)
            keys = [k for k in keys if k.startswith(query.get("prefix", "")) and k > query.get("start-after", "")]
            when = lambda k: time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(os.path.getmtime(os.path.join(base, k))))
            body = "".join(f"<Contents><Key>{k}</Key><LastModified>{when(k)}</LastModified></Contents>" for k in keys[:4])
            body += f"<IsTruncated>{'true' if len(keys) > 4 else 'false'}</IsTruncated>"
            # The answer is as the store was when it was asked, and arrives late.
            if fault("slowlist", once=True):
                hold()
            return self.answer(200, f"<ListBucketResult>{body}</ListBucketResult>".encode())
        if denied(key):
            return self.answer(500)
        file = os.path.join(base, key)
        if not os.path.isfile(file):
            return self.answer(404, b"<Code>NoSuchKey</Code>")
        with open(file, "rb") as f:
            data = f.read()
        if self.command == "GET" and key.endswith(".sqlite"):
            if fault("slow", once=True):
                hold()
            if fault("flip", once=True):
                data = data[:-1] + bytes([data[-1] ^ 1])
        return self.answer(200, data)

    do_HEAD = do_GET

    def do_PUT(self):
        path, _ = self.parts()
        data = self.rfile.read(int(self.headers["Content-Length"]))
        file = os.path.join(ROOT, path)
        if fault("full"):
            return self.answer(507)
        if fault("damage") and path.endswith(".sqlite"):
            data = data[:-1] + bytes([data[-1] ^ 1])
        os.makedirs(os.path.dirname(file), exist_ok=True)
        with open(file, "wb") as f:
            f.write(data)
        self.answer(200)

    def do_DELETE(self):
        path, _ = self.parts()
        try:
            os.remove(os.path.join(ROOT, path))
        except FileNotFoundError:
            pass
        self.answer(204)


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Store).serve_forever()
