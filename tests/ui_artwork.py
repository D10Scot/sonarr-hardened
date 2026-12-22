#!/usr/bin/env python3
"""Smoke probes that need a signed-in client and a metadata source (tests/smoke.sh runs this; stdlib only).

1. After a form login, / serves the application page and its JavaScript.
2. The shipped ImageResizer turns JPEG, PNG and WebP sources into resized files, and leaves a TIFF alone.

Artwork is only fetched on a series refresh, so this process acts as Sonarr's HTTP proxy and answers the metadata
service and the image URLs from the fixtures below. It never opens an outbound connection: any other host gets 502.
The container still resolves skyhook.sonarr.tv in DNS (Sonarr's certificate callback does so even with validation off).
"""
import base64
import http.client
import http.cookiejar
import http.server
import io
import json
import os
import platform
import secrets
import ssl
import struct
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib

BASE = os.environ["BASE"]
CONTAINER = os.environ["CONTAINER"]
API_KEY = os.environ["API_KEY"]
METADATA_HOST = "skyhook.sonarr.tv"
IMAGE_HOST = "fixtures.invalid"
# Ids that no real series has.
RESIZED, TIFF_SERIES = 999999901, 999999902


def fail(msg):
    print(f"smoke: {msg}", file=sys.stderr)
    sys.exit(1)


def png(width, height):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    rows = (b"\x00" + bytes((40, 90, 160)) * width) * height
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def tiff(width, height):
    """A valid, uncompressed RGB TIFF."""
    pixels = bytes((40, 90, 160)) * width * height
    entries = 9
    bits_at = 8 + 2 + entries * 12 + 4
    data_at = bits_at + 6
    tags = [(256, 3, 1, width), (257, 3, 1, height), (258, 3, 3, bits_at), (259, 3, 1, 1), (262, 3, 1, 2),
            (273, 4, 1, data_at), (277, 3, 1, 3), (278, 3, 1, height), (279, 4, 1, len(pixels))]
    ifd = struct.pack("<H", entries) + b"".join(struct.pack("<HHII", *t) for t in tags) + struct.pack("<I", 0)
    return b"II*\x00" + struct.pack("<I", 8) + ifd + struct.pack("<HHH", 8, 8, 8) + pixels


# A 40x60 JPEG and a 32x20 lossless WebP, one flat colour each, embedded because the standard library cannot encode
# either. Made with Pillow 13.0.0 (another libjpeg or libwebp may give different bytes):
#   c = lambda size: Image.new("RGB", size, (40, 90, 160))
#   c((40, 60)).save("p.jpg", "JPEG", quality=50, optimize=True); c((32, 20)).save("f.webp", "WEBP", lossless=True)
#   then base64 of each file
JPEG = base64.b64decode(
    "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABALDA4MChAODQ4SERATGCgaGBYWGDEjJR0oOjM9PDkzODdASFxOQERXRTc4UG1RV19iZ2hnPk1xeXBkeFxl"
    "Z2P/2wBDARESEhgVGC8aGi9jQjhCY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2P/wAARCAA8ACgDASIAAhEB"
    "AxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAX/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFgEBAQEAAAAAAAAAAAAAAAAAAAQF/8QAFBEBAAAAAAAAAAAA"
    "AAAAAAAAAP/aAAwDAQACEQMRAD8AkANRAAAAAAAAAAAAAAAAAAAAAAA//9k=")
WEBP = base64.b64decode("UklGRh4AAABXRUJQVlA4TBEAAAAvH8AEAAdQraIUtP+BiOh/AAA=")
IMAGES = {
    "/poster.jpg": ("image/jpeg", JPEG),
    "/banner.png": ("image/png", png(100, 20)),
    "/fanart.webp": ("image/webp", WEBP),
    "/tiff-poster.jpg": ("image/jpeg", tiff(40, 60)),
    "/tiff-banner.png": ("image/png", png(100, 20)),
}
SERIES_IMAGES = {
    RESIZED: [("Poster", "/poster.jpg"), ("Banner", "/banner.png"), ("Fanart", "/fanart.webp")],
    # Poster first: Sonarr resizes in this order, so once the banner is done the TIFF has been tried.
    TIFF_SERIES: [("Poster", "/tiff-poster.jpg"), ("Banner", "/tiff-banner.png")],
}
# file -> (width, height). No source has any of these heights, so a copy of a source cannot pass.
EXPECTED = {
    "poster-500.jpg": (333, 500), "poster-250.jpg": (167, 250),
    "banner-70.jpg": (350, 70), "banner-35.jpg": (175, 35),
    "fanart-360.jpg": (576, 360), "fanart-180.jpg": (288, 180),
}
served = set()
tunnels = []  # metadata connections the proxy accepted, whether or not a request followed


def show(tvdb_id):
    title = f"Smoke Fixture {tvdb_id}"
    return {
        "tvdbId": tvdb_id, "title": title, "slug": f"smoke-{tvdb_id}", "status": "ended",
        "images": [{"coverType": kind, "url": f"http://{IMAGE_HOST}{path}"} for kind, path in SERIES_IMAGES[tvdb_id]],
        "seasons": [], "episodes": [], "actors": [], "genres": [], "translations": [], "seasonTypes": [], "malIds": [], "aniListIds": [],
    }


class Proxy(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 20
    tunnel = None
    tls = None

    def log_message(self, *args):
        pass

    def reply(self, code, content_type="text/plain", body=b""):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_CONNECT(self):
        if self.path != f"{METADATA_HOST}:443":
            self.close_connection = True
            self.reply(502)
            return
        tunnels.append(self.path)
        self.send_response(200)
        self.end_headers()
        self.connection = self.tls.wrap_socket(self.connection, server_side=True)
        self.rfile = self.connection.makefile("rb")
        self.wfile = self.connection.makefile("wb", 0)
        self.tunnel = METADATA_HOST

    def do_GET(self):
        url = urllib.parse.urlsplit(self.path)
        if self.tunnel == METADATA_HOST:
            parts = url.path.strip("/").split("/")  # v2/tvdb/shows/<lang>/<id>/<season type>
            if parts[:3] == ["v2", "tvdb", "shows"] and len(parts) == 6 and parts[4] in map(str, SERIES_IMAGES):
                served.add(int(parts[4]))
                self.reply(200, "application/json", json.dumps(show(int(parts[4]))).encode())
                return
        elif url.scheme == "http" and url.hostname == IMAGE_HOST and url.path in IMAGES:
            served.add(url.path)
            self.reply(200, *IMAGES[url.path])
            return
        self.reply(502)

    do_HEAD = do_GET


def run(what, seconds, args):
    try:
        return subprocess.run(args, capture_output=True, timeout=seconds)
    except subprocess.TimeoutExpired:
        return fail(f"{what} did not finish within {seconds}s")


def docker(*args):
    return run(f"docker {args[0]}", 20, ["docker", *args])


def start_proxy(workdir):
    cert, key = f"{workdir}/cert.pem", f"{workdir}/key.pem"
    made = run("openssl req", 20, ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                                   "-subj", f"/CN={METADATA_HOST}", "-keyout", key, "-out", cert])
    if made.returncode != 0:
        fail("openssl could not make the fixture proxy's certificate")
    Proxy.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    Proxy.tls.load_cert_chain(cert, key)
    if platform.system() == "Darwin":  # Docker Desktop: the host is reached by name, not by the network gateway.
        bind, name = "127.0.0.1", "host.docker.internal"
    else:
        found = docker("inspect", "-f", "{{range .NetworkSettings.Networks}}{{.Gateway}}{{end}}", CONTAINER)
        bind = name = found.stdout.decode().strip()
        if not bind:
            fail("could not read the container's network gateway")
    server = http.server.ThreadingHTTPServer((bind, 0), Proxy)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return name, server.server_address[1]


def api(method, path, body=None, context=None):
    request = urllib.request.Request(f"{BASE}/api/v3/{path}", method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"X-Api-Key": API_KEY, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return json.loads(response.read())
    except urllib.error.HTTPError as error:  # The body is not printed: host config holds secrets.
        fail(f"{method} /api/v3/{path} answered {error.code}" + (f"; {context()}" if context else ""))
    except OSError:
        fail(f"{method} /api/v3/{path} did not answer" + (f"; {context()}" if context else ""))


def check_signed_in_ui(user, password):
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    form = urllib.parse.urlencode({"username": user, "password": password}).encode()
    try:
        opener.open(f"{BASE}/login", data=form, timeout=20).close()
        with opener.open(f"{BASE}/", timeout=20) as response:
            final, page = response.geturl(), response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        fail(f"signing in to the UI answered {error.code}")
    except (OSError, http.client.HTTPException) as error:
        fail(f"signing in to the UI did not get an answer ({getattr(error, 'reason', error)})")
    if "/login" in final:
        fail("form login did not open the UI")
    scripts = [piece.split('"')[0] for piece in page.split('src="')[1:] if ".js" in piece.split('"')[0]]
    if not scripts:
        fail("the UI page at / loads no JavaScript (frontend build missing?)")
    for src in scripts:
        try:
            with opener.open(urllib.parse.urljoin(f"{BASE}/", src), timeout=20) as response:
                kind, size = response.headers.get_content_type(), len(response.read())
        except urllib.error.HTTPError as error:
            fail(f"the UI's JavaScript answered {error.code} (frontend build missing?)")
        except (OSError, http.client.HTTPException) as error:
            fail(f"the UI's JavaScript did not arrive ({getattr(error, 'reason', error)})")
        if "javascript" not in kind or size == 0:
            fail(f"the UI's JavaScript came back as {kind}, {size} bytes")


def covers(series_id):
    """The files Sonarr has written for a series, name -> bytes."""
    copied = docker("cp", f"{CONTAINER}:/config/MediaCover/{series_id}", "-")
    if copied.returncode != 0:
        return {}
    with tarfile.open(fileobj=io.BytesIO(copied.stdout)) as archive:
        return {m.name.split("/")[-1]: archive.extractfile(m).read() for m in archive.getmembers() if m.isfile()}


def jpeg_size(data):
    if data[:2] != b"\xff\xd8":
        return None
    at = 2
    while at + 9 <= len(data) and data[at] == 0xFF:
        marker, length = data[at + 1], struct.unpack(">H", data[at + 2:at + 4])[0]
        if marker in (0xC0, 0xC1, 0xC2):
            height, width = struct.unpack(">HH", data[at + 5:at + 9])
            return width, height
        at += 2 + length
    return None


def wait_for(series_id, names):
    deadline = time.monotonic() + 25
    while True:
        files = covers(series_id)
        wrong = {n: jpeg_size(files[n]) if n in files else "missing" for n in names}
        wrong = {n: got for n, got in wrong.items() if got != EXPECTED[n]}
        if not wrong:
            return files
        if time.monotonic() > deadline:
            return fail("artwork was not resized: " + ", ".join(f"{n} is {got}, wanted {EXPECTED[n]}" for n, got in wrong.items()))
        time.sleep(1)


def main():
    if api("GET", "series"):
        fail("the container already has series: /config is not fresh, so old files could pass")
    with tempfile.TemporaryDirectory() as workdir:
        proxy_host, proxy_port = start_proxy(workdir)
        user, password = "smoke", secrets.token_urlsafe(24)
        config = api("GET", "config/host")
        config.update(username=user, password=password, passwordConfirmation=password, proxyEnabled=True,
                      proxyType="http", proxyHostname=proxy_host, proxyPort=proxy_port,
                      certificateValidation="disabled")
        api("PUT", "config/host", config)
        check_signed_in_ui(user, password)

        profile = api("GET", "qualityprofile")[0]["id"]
        ids = {}
        for tvdb_id in (RESIZED, TIFF_SERIES):
            def reach(tvdb_id=tvdb_id):
                if tvdb_id in served:
                    return "the fixture proxy did answer the metadata request"
                if tunnels:  # The proxy name works, so what failed is what Sonarr does next inside the tunnel.
                    return (f"Sonarr reached the fixture proxy but sent no metadata request. Possible cause: the container "
                            f"has to resolve {METADATA_HOST} in DNS (Sonarr's certificate check looks it up); a TLS "
                            "failure looks the same")
                return f"the container could not reach the fixture proxy at {proxy_host}:{proxy_port}"

            added = api("POST", "series", {"tvdbId": tvdb_id, "title": show(tvdb_id)["title"], "qualityProfileId": profile,
                                           "path": f"/tmp/smoke-{tvdb_id}", "seasons": [], "monitored": False}, reach)
            ids[tvdb_id] = added["id"]
            if tvdb_id not in served:
                fail(f"the series was added without a metadata request to the fixture proxy at {proxy_host}:{proxy_port}")

        wait_for(ids[RESIZED], list(EXPECTED))
        files = wait_for(ids[TIFF_SERIES], ["banner-70.jpg", "banner-35.jpg"])
        unserved = sorted(set(IMAGES) - served)
        if unserved:
            fail(f"Sonarr did not fetch {', '.join(unserved)} through the fixture proxy")
        resized = sorted(n for n in files if n.startswith("poster-"))
        if resized:
            fail(f"a TIFF was decoded: ImageResizer wrote {', '.join(resized)}")
        if files.get("poster.jpg", b"")[:4] != b"II*\x00":
            fail("the TIFF poster was not downloaded, so the TIFF probe proves nothing")

    try:
        with urllib.request.urlopen(f"{BASE}/ping", timeout=10) as response:
            response.read()
    except OSError:
        fail("the app stopped answering /ping after the artwork probe")
    print("smoke: UI, login, ffprobe and artwork resizing (JPEG, PNG, WebP; TIFF refused) passed")


if __name__ == "__main__":
    main()
