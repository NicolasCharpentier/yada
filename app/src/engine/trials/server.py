"""A server that misbehaves on demand: the first folder of the path says how. server.py PORT-FILE LOG"""
import http.server, sys, time

DATA = bytes((i * 7 + i // 251) % 256 for i in range(3_000_000))
seen = {}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        how = self.path.split("/")[1]
        seen[self.path] = n = seen.get(self.path, 0) + 1
        start = int(self.headers.get("Range", "bytes=0-")[6:-1])
        with open(sys.argv[2], "a") as f: f.write(f"{self.path} {start}\n")
        if how == "redirect":
            self.send_response(302)
            self.send_header("Location", self.path.replace("/redirect/", "/ok/"))
            self.send_header("Content-Length", "0")
            return self.end_headers()
        if how == "404" or (how == "503" and n == 1): return self.send_error(int(how))
        if how == "portal":
            self.send_response(200)
            self.send_header("Content-Length", "5")
            self.end_headers()
            return self.wfile.write(b"login")
        data = DATA
        if how == "damaged" or (how == "damaged-once" and n == 1): data = b"x" + DATA[1:]
        if how == "no-range": start = 0
        self.send_response(200 if how == "no-range" else 206)
        self.send_header("Content-Length", str(len(data) - start))
        if how != "no-range": self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
        self.end_headers()
        end = min(start + 1_000_000, len(data)) if how == "cut" else len(data)
        if how == "silent" and n == 1: end = 500_000
        step = 65536
        for i in range(start, end, step):
            self.wfile.write(data[i:min(i + step, end)])
            if how == "slow": time.sleep(0.04)
        if how == "silent" and n == 1: time.sleep(20)
        if end < len(data): self.close_connection = True


if __name__ == "__main__":
    port = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    s = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
    s.daemon_threads = True
    s.handle_error = lambda *a: None  # the client hangs up on purpose
    with open(sys.argv[1], "w") as f: f.write(str(s.server_port))
    s.serve_forever()
