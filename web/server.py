"""Snag for the browser: a small local server that downloads YouTube videos with yt-dlp."""

import ipaddress
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, urlparse

PORT = 8080
JOB_LIFETIME = 3600
MAX_RUNNING_JOBS = 3
MAX_BODY_BYTES = 10_000
# Other devices on the Wi-Fi need this key. It lives only as long as the server runs.
LAN_KEY = secrets.token_urlsafe(16) if "lan" in sys.argv[1:] else None
# Browsers can request a download link twice, so the file stays for a while after the first send.
FILE_LIFETIME = 300
WEB = Path(__file__).resolve().parent
PAGES = {
    "/": WEB / "index.html",
    "/about": WEB.parent / "docs" / "index.html",
    "/icon.png": WEB.parent / "docs" / "icon.png",
    "/screenshot.png": WEB.parent / "docs" / "screenshot.png",
}
CONTENT_TYPES = {".html": "text/html; charset=utf-8", ".png": "image/png"}
FORMAT_ID = re.compile(r"^[0-9A-Za-z_-]+$")
PROGRESS_TEMPLATE = "download:PROG|%(info.format_id)s|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s"

# yt-dlp needs ffmpeg and deno from Homebrew, which a short PATH can miss.
os.environ["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", "")
TOOL = shutil.which("yt-dlp")
WORK_FOLDER = Path(tempfile.mkdtemp(prefix="snag-web-"))

jobs = {}
jobs_lock = threading.Lock()


class AppError(Exception):
    pass


def is_youtube(url):
    parts = urlparse(url)
    host = parts.hostname or ""
    return parts.scheme in ("http", "https") and (host in ("youtu.be", "youtube.com") or host.endswith(".youtube.com"))


def is_ip(host):
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        return False


def last_error(output):
    errors = [line[7:] for line in output.splitlines() if line.startswith("ERROR: ")]
    return errors[-1] if errors else None


def look_up(url):
    if not TOOL:
        raise AppError("yt-dlp is missing. Install it with: brew install yt-dlp")
    result = subprocess.run([TOOL, "-J", "--no-playlist", "--no-warnings", "--", url], capture_output=True, text=True)
    if result.returncode != 0:
        raise AppError(last_error(result.stderr) or "Could not read this video.")
    try:
        return parse(json.loads(result.stdout))
    except json.JSONDecodeError:
        raise AppError("Could not read this video.")


def parse(info):
    formats = info.get("formats") or []

    def size(format):
        return format.get("filesize") or format.get("filesize_approx") or 0

    def codec(format, key):
        return format.get(key) or "none"

    # yt-dlp ranks resolution by the smaller side, which keeps vertical videos correct.
    def resolution(format):
        return min(format.get("width") or 0, format.get("height") or 0)

    # H.264 plays everywhere. YouTube has no H.264 above 1080p, and AV1 plays on newer Apple devices.
    def rank(format):
        video_codec = codec(format, "vcodec")
        if video_codec.startswith("avc1"):
            return 2
        return 1 if video_codec.startswith("av01") else 0

    audio_bytes = max((size(format) for format in formats if codec(format, "vcodec") == "none" and codec(format, "acodec") != "none"), default=0)
    videos = [format for format in formats if codec(format, "vcodec") != "none" and resolution(format) >= 144]
    qualities = []
    for value in sorted({resolution(format) for format in videos}, reverse=True):
        best = max((format for format in videos if resolution(format) == value), key=lambda format: (rank(format), size(format)))
        has_audio = codec(best, "acodec") != "none"
        video_bytes = size(best)
        qualities.append({
            "resolution": value,
            "formatId": best["format_id"],
            "hasAudio": has_audio,
            "bytes": video_bytes + (0 if has_audio else audio_bytes) if video_bytes else None,
        })
    qualities.append({"resolution": None, "formatId": "audio", "hasAudio": True, "bytes": None})

    return {
        "title": info.get("title") or "Untitled",
        "channel": info.get("channel") or info.get("uploader") or "",
        "duration": int(info.get("duration") or 0),
        "thumbnail": info.get("thumbnail"),
        "qualities": qualities,
    }


def start_job(url, format_id, has_audio):
    remove_old_jobs()
    job_id = uuid.uuid4().hex
    folder = WORK_FOLDER / job_id
    arguments = [TOOL, "--no-playlist", "--newline", "--no-simulate", "--progress",
                 "--print", "after_move:filepath",
                 "--progress-template", PROGRESS_TEMPLATE,
                 "--progress-template", "postprocess:POST",
                 "-P", str(folder), "-P", "temp:" + str(folder / "partial"),
                 "-o", "%(title)s.%(ext)s"]
    if format_id == "audio":
        arguments += ["-f", "ba", "-x", "--audio-format", "mp3", "--audio-quality", "0"]
    elif has_audio:
        arguments += ["-f", format_id]
    else:
        arguments += ["-f", f"{format_id}+ba[ext=m4a]/{format_id}+ba", "--merge-output-format", "mp4"]
    arguments += ["--", url]

    process = subprocess.Popen(arguments, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    job = {"stage": "downloading", "progress": 0.0, "speed": "", "timeLeft": "", "error": None,
           "path": None, "folder": folder, "process": process, "created": time.time()}
    with jobs_lock:
        jobs[job_id] = job
    threading.Thread(target=follow_job, args=(job, 1 if has_audio else 2), daemon=True).start()
    return job_id


def follow_job(job, stream_count):
    format_ids = []
    output = []
    for line in job["process"].stdout:
        line = line.rstrip("\n")
        output.append(line)
        if line.startswith("PROG|"):
            parts = [part.strip() for part in line.split("|")]
            if len(parts) != 5:
                continue
            if parts[1] not in format_ids:
                format_ids.append(parts[1])
            try:
                percent = float(parts[2].rstrip("%")) / 100
            except ValueError:
                percent = 0
            total = max(stream_count, len(format_ids))
            job["progress"] = min(1, (len(format_ids) - 1 + percent) / total)
            job["speed"] = "" if "Unknown" in parts[3] else parts[3]
            job["timeLeft"] = parts[4] if ":" in parts[4] else ""
        elif line == "POST":
            job["stage"] = "finishing"
        # Only a regular file inside the job folder may be sent, whatever else yt-dlp prints.
        elif line.startswith("/"):
            candidate = Path(line)
            if not candidate.is_symlink() and candidate.resolve().is_relative_to(job["folder"].resolve()):
                job["path"] = str(candidate)

    code = job["process"].wait()
    if job["stage"] == "cancelled":
        return
    if code == 0 and job["path"]:
        job["stage"] = "done"
    else:
        job["stage"] = "failed"
        job["error"] = last_error("\n".join(output)) or "Download failed. Try again or pick another quality."


def remove_job(job_id):
    with jobs_lock:
        job = jobs.pop(job_id, None)
    if job:
        if job["process"].poll() is None:
            job["stage"] = "cancelled"
            job["process"].terminate()
        shutil.rmtree(job["folder"], ignore_errors=True)


def remove_old_jobs():
    with jobs_lock:
        old = [job_id for job_id, job in jobs.items() if time.time() - job["created"] > JOB_LIFETIME]
    for job_id in old:
        remove_job(job_id)


class Handler(BaseHTTPRequestHandler):
    def is_trusted(self, is_api):
        # A web page can point its own domain name at this server (DNS rebinding). Real visits use localhost or an IP address.
        host = self.headers.get("Host", "")
        hostname = urlparse("//" + host).hostname or ""
        if hostname != "localhost" and not is_ip(hostname):
            return False
        origin = self.headers.get("Origin")
        if origin is not None and urlparse(origin).netloc != host:
            return False
        # Another site must not start or read downloads, even with a request that has no Origin header.
        return not is_api or self.headers.get("Sec-Fetch-Site", "same-origin") in ("same-origin", "none")

    def has_key(self, query_key):
        if not LAN_KEY or self.client_address[0] == "127.0.0.1":
            return True
        cookie_keys = [part.strip().removeprefix("snag_key=") for part in self.headers.get("Cookie", "").split(";")
                       if part.strip().startswith("snag_key=")]
        return any(secrets.compare_digest(key.encode(), LAN_KEY.encode()) for key in cookie_keys + [query_key])

    def do_GET(self):
        parts = urlparse(self.path)
        if not self.is_trusted(parts.path.startswith("/api/")):
            return self.send_json({"error": "Open Snag from its own address."}, 403)
        query_key = parse_qs(parts.query).get("key", [""])[0]
        if not self.has_key(query_key):
            return self.send_json({"error": "Open the address with the key that Snag printed in Terminal."}, 403)
        if LAN_KEY and query_key:
            # Keeps the key in a cookie and out of the address bar and history.
            self.send_response(303)
            self.send_header("Set-Cookie", f"snag_key={LAN_KEY}; HttpOnly; SameSite=Strict; Path=/")
            self.send_header("Location", parts.path)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        segments = parts.path.strip("/").split("/")
        if parts.path in PAGES:
            self.send_page(PAGES[parts.path])
        elif parts.path == "/api/info":
            url = parse_qs(parts.query).get("url", [""])[0].strip()
            if not is_youtube(url):
                return self.send_json({"error": "This is not a YouTube link."}, 400)
            try:
                self.send_json(look_up(url))
            except AppError as error:
                self.send_json({"error": str(error)}, 422)
        elif len(segments) == 3 and segments[:2] == ["api", "jobs"]:
            with jobs_lock:
                job = jobs.get(segments[2])
                snapshot = {key: job[key] for key in ("stage", "progress", "speed", "timeLeft", "error")} if job else None
            if not snapshot:
                return self.send_json({"error": "This download is gone. Start it again."}, 404)
            self.send_json(snapshot)
        elif len(segments) == 4 and segments[:2] == ["api", "jobs"] and segments[3] == "file":
            self.send_download(segments[2])
        else:
            self.send_json({"error": "Not found."}, 404)

    def do_POST(self):
        if not self.is_trusted(True):
            return self.send_json({"error": "Open Snag from its own address."}, 403)
        if not self.has_key(""):
            return self.send_json({"error": "Open the address with the key that Snag printed in Terminal."}, 403)
        segments = urlparse(self.path).path.strip("/").split("/")
        if segments == ["api", "jobs"]:
            try:
                length = int(self.headers.get("Content-Length", 0))
            except ValueError:
                return self.send_json({"error": "Invalid request."}, 400)
            if not 0 <= length <= MAX_BODY_BYTES:
                return self.send_json({"error": "This request is too large."}, 413)
            try:
                body = json.loads(self.rfile.read(length) or b"{}")
            except json.JSONDecodeError:
                return self.send_json({"error": "Invalid request."}, 400)
            if not isinstance(body, dict):
                return self.send_json({"error": "Invalid request."}, 400)
            url = str(body.get("url", "")).strip()
            format_id = str(body.get("formatId", ""))
            if not TOOL:
                return self.send_json({"error": "yt-dlp is missing. Install it with: brew install yt-dlp"}, 500)
            if not is_youtube(url) or not FORMAT_ID.match(format_id):
                return self.send_json({"error": "This is not a YouTube link."}, 400)
            with jobs_lock:
                running = sum(job["process"].poll() is None for job in jobs.values())
                if running >= MAX_RUNNING_JOBS:
                    return self.send_json({"error": "Snag is busy with other downloads. Try again when one finishes."}, 429)
            self.send_json({"id": start_job(url, format_id, bool(body.get("hasAudio")))})
        elif len(segments) == 4 and segments[:2] == ["api", "jobs"] and segments[3] == "cancel":
            remove_job(segments[2])
            self.send_json({})
        else:
            self.send_json({"error": "Not found."}, 404)

    def send_page(self, path):
        content = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", CONTENT_TYPES[path.suffix])
        self.send_header("Content-Length", str(len(content)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(content)

    def send_json(self, value, status=200):
        content = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(content)

    def send_download(self, job_id):
        with jobs_lock:
            job = jobs.get(job_id)
            if not job or job["stage"] != "done" or not job["path"]:
                return self.send_json({"error": "This download is not ready."}, 404)
            path = Path(job["path"])
            folder = job["folder"]
        if path.is_symlink() or not path.is_file() or not path.resolve().is_relative_to(folder.resolve()):
            return self.send_json({"error": "This download is gone."}, 404)
        ascii_name = path.name.encode("ascii", "ignore").decode().replace('"', "") or "video" + path.suffix
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(path.stat().st_size))
        self.send_header("Content-Disposition", f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{quote(path.name)}")
        self.end_headers()
        if not job.get("removal"):
            job["removal"] = threading.Timer(FILE_LIFETIME, remove_job, args=(job_id,))
            job["removal"].daemon = True
            job["removal"].start()
        with path.open("rb") as file:
            shutil.copyfileobj(file, self.wfile)

    def log_message(self, format, *arguments):
        pass


def main():
    host = "0.0.0.0" if "lan" in sys.argv[1:] else "127.0.0.1"
    server = ThreadingHTTPServer((host, PORT), Handler)
    # Closing the Terminal window or a plain kill should clean up like Ctrl+C does.
    for stop_signal in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(stop_signal, signal.default_int_handler)
    print(f"Snag is running at http://localhost:{PORT}")
    if host == "0.0.0.0":
        address = subprocess.run(["ipconfig", "getifaddr", "en0"], capture_output=True, text=True).stdout.strip()
        print(f"On your Wi-Fi, open http://{address or '<this Mac IP>'}:{PORT}/?key={LAN_KEY}")
    print("Press Ctrl+C to stop.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        for job_id in list(jobs):
            remove_job(job_id)
        shutil.rmtree(WORK_FOLDER, ignore_errors=True)


if __name__ == "__main__":
    main()
