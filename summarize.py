"""
Church of the Open Bore - backend.

1. Opens the Vimeo page with Playwright (using cookies from the FB_COOKIES secret)
   and finds the newest video link.
2. Skips it if it's already in summaries.json (so extra cron runs are harmless).
3. Downloads the audio with yt-dlp.
4. Uploads the audio to Gemini (gemini-2.5-flash) for transcription + summary.
5. Writes the new entry to the top of summaries.json.
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

from google import genai
from google.genai import types
from playwright.sync_api import sync_playwright
from pydantic import BaseModel
from yt_dlp import YoutubeDL
from yt_dlp.utils import match_filter_func

# Every run checks ALL of these Vimeo pages for new videos. Nothing is tied to a
# particular source: each video is labelled from when it was streamed (see
# service_date_and_label), so regular and one-off services are handled the same way.
SOURCES = [
    {"name": "event", "url": os.environ.get("TARGET_URL", "https://vimeo.com/event/5071985").rstrip("/")},
    {"name": "channel", "url": os.environ.get("NIGHT_URL", "https://vimeo.com/channels/cod").rstrip("/")},
]
# How many of the newest videos to check per source on every run. Anything already
# summarized is skipped, so a missed service gets picked up automatically by the
# next run. Raise it from the manual "Run workflow" form to backfill further.
LATEST_COUNT = max(1, int(os.environ.get("LATEST_COUNT") or 3))
# Optional: summarize one specific video URL instead (manual runs only).
VIDEO_URL = (os.environ.get("VIDEO_URL") or "").strip()
# Optional (manual runs): only summarize videos streamed on this date (YYYY-MM-DD).
TARGET_DATE = (os.environ.get("TARGET_DATE") or "").strip()
# Optional (manual runs): re-summarize even if the video is already in summaries.json.
FORCE = (os.environ.get("FORCE") or "").strip().lower() == "true"
# gemini-2.5-flash is closed to new accounts; override with the GEMINI_MODEL env var if needed.
GEMINI_MODEL = (os.environ.get("GEMINI_MODEL") or "gemini-3.5-flash-lite").strip()
SUMMARIES_FILE = Path("summaries.json")
WORK_DIR = Path(".work")
DEBUG_DIR = Path("debug")
LOCAL_TZ = ZoneInfo("America/New_York")

WORK_DIR.mkdir(exist_ok=True)
DEBUG_DIR.mkdir(exist_ok=True)


# --------------------------------------------------------------------------- #
# Live status (feeds the app's Console tab)
# Published as status.json on a separate "status" branch that is force-pushed as a
# single commit, so it never adds history to main. Failures here never break a run.
# --------------------------------------------------------------------------- #
STATUS_DIR = Path(".status")


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


class Status:
    MIN_INTERVAL = 6  # seconds between non-forced publishes

    def __init__(self) -> None:
        self.state = "running"
        self.step = "Starting"
        self.log: list[dict] = []
        self.n_sources = len(SOURCES)
        self.src_idx = 0
        self.src_name = ""
        self.src_total: int | None = None  # None until the source has been scanned
        self.src_done = 0
        self.phase = 0.0
        self.added = 0
        self.started = _now_iso()
        shutil.rmtree(STATUS_DIR, ignore_errors=True)  # discard the workflow's early "starting" stub
        self._last = 0.0
        self._ready = False
        self._committed = False
        self._fails = 0
        repo = os.environ.get("GITHUB_REPOSITORY", "")
        token = os.environ.get("GITHUB_TOKEN", "")
        self.remote = os.environ.get("STATUS_REMOTE") or (
            f"https://x-access-token:{token}@github.com/{repo}.git" if repo and token else ""
        )
        self.run_url = (
            f"{os.environ.get('GITHUB_SERVER_URL', 'https://github.com')}/{repo}"
            f"/actions/runs/{os.environ.get('GITHUB_RUN_ID', '')}"
            if repo and os.environ.get("GITHUB_RUN_ID") else ""
        )

    # -- progress ----------------------------------------------------------
    @property
    def progress(self) -> float:
        if self.state != "running":
            return 1.0
        if self.src_total is None:
            inner = 0.0
        elif self.src_total == 0:
            inner = 1.0
        else:
            inner = min(1.0, (self.src_done + self.phase) / self.src_total)
        return min(0.99, (self.src_idx + inner) / max(self.n_sources, 1))

    def snapshot(self) -> dict:
        return {
            "state": self.state,
            "step": self.step,
            "source": self.src_name,
            "progress": round(self.progress, 3),
            "started": self.started,
            "updated": _now_iso(),
            "run_url": self.run_url,
            "log": self.log[-80:],
        }

    # -- updates -----------------------------------------------------------
    def say(self, msg: str) -> None:
        print(msg, flush=True)
        self.log.append({"t": datetime.now(LOCAL_TZ).strftime("%H:%M:%S"), "msg": msg.strip()})
        self.publish()

    def set_step(self, text: str) -> None:
        self.step = text
        self.publish()

    def video_phase(self, fraction: float, text: str) -> None:
        self.phase = max(0.0, min(1.0, fraction))
        self.step = text
        self.publish()

    def begin_source(self, idx: int, name: str) -> None:
        self.src_idx, self.src_name = idx, name
        self.src_total, self.src_done, self.phase = None, 0, 0.0
        self.say(f"--- Source: {name} ---")

    def video_finished(self, added: bool) -> None:
        if added:
            self.src_done += 1
            self.added += 1
        elif self.src_total:
            self.src_total -= 1  # planned but not processed (e.g. still live)
        self.phase = 0.0

    def finish(self, error: bool) -> None:
        self.state = "error" if error else "idle"
        n = self.added
        what = f"{n} new summar{'y' if n == 1 else 'ies'}"
        self.step = f"Finished with errors - {what}" if error else f"Finished - {what}"
        self.src_name = ""
        self.say(self.step)
        self.publish(force=True)

    # -- publishing --------------------------------------------------------
    def _git(self, *args: str) -> None:
        subprocess.run(["git", "-C", str(STATUS_DIR), *args], check=True,
                       capture_output=True, timeout=90)

    def publish(self, force: bool = False) -> None:
        if not self.remote or self._fails >= 3:
            return
        now = time.time()
        if not force and now - self._last < self.MIN_INTERVAL:
            return
        self._last = now
        try:
            STATUS_DIR.mkdir(exist_ok=True)
            (STATUS_DIR / "status.json").write_text(
                json.dumps(self.snapshot(), ensure_ascii=False))
            if not self._ready:
                self._git("init", "-q", "-b", "status")
                self._git("config", "user.name", "github-actions[bot]")
                self._git("config", "user.email", "41898282+github-actions[bot]@users.noreply.github.com")
                self._git("remote", "add", "origin", self.remote)
                self._ready = True
            self._git("add", "status.json")
            if self._committed:
                self._git("commit", "-q", "--amend", "-m", "status")
            else:
                self._git("commit", "-q", "-m", "status")
                self._committed = True
            self._git("push", "-q", "--force", "origin", "status")
            self._fails = 0
        except Exception as e:  # never let status reporting break the real job
            self._fails += 1
            print(f"(status publish failed: {type(e).__name__})", flush=True)


ST = Status()


def _dl_hook(d: dict) -> None:
    if d.get("status") == "downloading":
        total = d.get("total_bytes") or d.get("total_bytes_estimate")
        got = d.get("downloaded_bytes") or 0
        if total:
            ST.video_phase(0.02 + 0.33 * got / total, f"Downloading audio ({got * 100 // total}%)")
    elif d.get("status") == "finished":
        ST.video_phase(0.35, "Converting audio")


# --------------------------------------------------------------------------- #
# Cookies (FB_COOKIES secret)
# Accepts either a JSON array (Cookie-Editor / EditThisCookie export)
# or a Netscape cookies.txt file pasted as-is.
# --------------------------------------------------------------------------- #
SAMESITE = {
    "no_restriction": "None", "none": "None",
    "lax": "Lax", "strict": "Strict", "unspecified": "Lax",
}


def load_cookies() -> list[dict]:
    raw = os.environ.get("FB_COOKIES", "").strip()
    if not raw:
        print("FB_COOKIES is empty - continuing without cookies.")
        return []

    cookies: list[dict] = []
    if raw.startswith("["):
        for c in json.loads(raw):
            expires = c.get("expirationDate", c.get("expires", -1))
            cookies.append({
                "name": c["name"],
                "value": c["value"],
                "domain": c["domain"],
                "path": c.get("path", "/"),
                "expires": int(expires) if expires and expires > 0 else -1,
                "secure": bool(c.get("secure", True)),
                "httpOnly": bool(c.get("httpOnly", False)),
                "sameSite": SAMESITE.get(str(c.get("sameSite", "lax")).lower(), "Lax"),
            })
    else:
        for line in raw.splitlines():
            http_only = line.startswith("#HttpOnly_")
            if http_only:
                line = line[len("#HttpOnly_"):]
            if not line.strip() or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) != 7:
                continue
            domain, _, path, secure, expires, name, value = parts
            cookies.append({
                "name": name, "value": value, "domain": domain, "path": path,
                "expires": int(expires) if expires.isdigit() and int(expires) > 0 else -1,
                "secure": secure.upper() == "TRUE",
                "httpOnly": http_only,
                "sameSite": "Lax",
            })
    print(f"Loaded {len(cookies)} cookies.")
    return cookies


def write_netscape(cookies: list[dict], path: Path) -> Path | None:
    if not cookies:
        return None
    lines = ["# Netscape HTTP Cookie File"]
    for c in cookies:
        lines.append("\t".join([
            c["domain"],
            "TRUE" if c["domain"].startswith(".") else "FALSE",
            c["path"],
            "TRUE" if c["secure"] else "FALSE",
            str(max(c["expires"], 0)),
            c["name"],
            c["value"],
        ]))
    path.write_text("\n".join(lines) + "\n")
    return path


# --------------------------------------------------------------------------- #
# Step 1: find the newest video with Playwright
# --------------------------------------------------------------------------- #
VIDEO_PATTERNS = [
    re.compile(r"^https://vimeo\.com/event/\d+/videos/[\w]+$"),   # event video
    re.compile(r"^https://vimeo\.com/\d{6,}(?:/[0-9a-f]+)?$"),    # plain video
    re.compile(r"^https://vimeo\.com/[\w.-]+/videos/\d+$"),       # user/videos/ID
    re.compile(r"^https://vimeo\.com/channels/[\w-]+/\d+$"),      # channel video
]


def video_id_from_url(url: str) -> str:
    m = re.match(r"^https://vimeo\.com/(\d+)", url)
    if m:
        return m.group(1)
    return url.rstrip("/").rsplit("/", 1)[-1] or hashlib.sha1(url.encode()).hexdigest()[:12]


def find_video_urls(target: str, tag: str, cookies: list[dict]) -> list[str]:
    ST.set_step("Looking for the newest videos")
    if "/channels/" in target or target.endswith("/videos"):
        pages = [target]
    else:
        pages = [f"{target}/videos", target]

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        context = browser.new_context(
            user_agent=(
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                "(KHTML, like Gecko) Chrome/124.0 Safari/537.36"
            ),
            viewport={"width": 1366, "height": 900},
        )
        if cookies:
            context.add_cookies(cookies)
        page = context.new_page()

        for i, url in enumerate(pages):
            print(f"Opening {url}")
            try:
                page.goto(url, wait_until="domcontentloaded", timeout=60_000)
                page.wait_for_load_state("networkidle", timeout=30_000)
            except Exception as e:  # networkidle can time out on busy pages; keep going
                print(f"  (load warning: {e})")
            page.wait_for_timeout(3000)
            page.mouse.wheel(0, 1500)  # trigger lazy loading
            page.wait_for_timeout(1500)

            hrefs = page.eval_on_selector_all("a[href]", "els => els.map(e => e.href)")
            hrefs = [h.split("?")[0].split("#")[0].rstrip("/") for h in hrefs]
            candidates = [h for h in hrefs if any(pat.match(h) for pat in VIDEO_PATTERNS)]

            (DEBUG_DIR / f"{tag}_page{i}_links.txt").write_text("\n".join(hrefs))
            page.screenshot(path=str(DEBUG_DIR / f"{tag}_page{i}.png"), full_page=True)

            if candidates:
                browser.close()
                # Vimeo lists newest first; keep that order, drop duplicates.
                urls = list(dict.fromkeys(candidates))
                ST.say(f"Found {len(urls)} videos on the page")
                return urls

        browser.close()
    raise RuntimeError(
        f"[{tag}] No video links found at {target}. Check the 'debug' artifact (screenshots + link list) "
        "from this workflow run, and your FB_COOKIES secret."
    )


# --------------------------------------------------------------------------- #
# Step 2: download audio
# --------------------------------------------------------------------------- #
def _auth_opts() -> dict:
    """Optional Vimeo login for yt-dlp (VIMEO_USERNAME / VIMEO_PASSWORD secrets)."""
    u, pw = os.environ.get("VIMEO_USERNAME", ""), os.environ.get("VIMEO_PASSWORD", "")
    return {"username": u, "password": pw} if u and pw else {}


def _short(e: Exception) -> str:
    return re.sub(r"\x1b\[[0-9;]*m", "", str(e)).replace("ERROR: ", "").strip()[:140]


def extract_with_fallback(url: str, opts: dict, download: bool):
    """Try the normal video page first, then the embeddable player page, which
    often works for public videos even when the web page demands a login."""
    candidates = [url]
    vid = video_id_from_url(url)
    if vid.isdigit():
        candidates.append(f"https://player.vimeo.com/video/{vid}")
    last: Exception | None = None
    for c in candidates:
        try:
            with YoutubeDL({**opts, **_auth_opts()}) as ydl:
                return ydl.extract_info(c, download=download)
        except Exception as e:
            last = e
            ST.say(f"Vimeo refused {c.split('//', 1)[1][:40]}: {_short(e)}")
    raise last  # type: ignore[misc]


def download_audio(url: str, cookiefile: Path | None) -> tuple[Path, dict] | None:
    opts = {
        "format": "bestaudio/best",
        "outtmpl": str(WORK_DIR / "audio.%(ext)s"),
        "noplaylist": True,
        "quiet": True,
        "no_warnings": True,
        "match_filter": match_filter_func("!is_live"),  # never try to record a live stream
        "postprocessors": [
            {"key": "FFmpegExtractAudio", "preferredcodec": "mp3", "preferredquality": "48"}
        ],
        # mono + 16 kHz keeps the file small and is plenty for speech
        "postprocessor_args": {"ffmpeg": ["-ac", "1", "-ar", "16000"]},
        "http_headers": {"Referer": "https://vimeo.com/"},
        "progress_hooks": [_dl_hook],
    }
    if cookiefile:
        opts["cookiefile"] = str(cookiefile)

    (WORK_DIR / "audio.mp3").unlink(missing_ok=True)
    info = extract_with_fallback(url, opts, True)

    audio = WORK_DIR / "audio.mp3"
    if not info or not audio.exists():
        return None
    ST.say(f"Audio ready ({audio.stat().st_size / 1_000_000:.1f} MB)")
    return audio, info


# --------------------------------------------------------------------------- #
# Step 3: Gemini transcription + summary
# --------------------------------------------------------------------------- #
class ServiceSummary(BaseModel):
    tldr: str
    scriptures: list[str]
    key_takeaways: list[str]
    rhetorical_themes: list[str]


PROMPT = """You are summarizing the audio recording of a church service for members who missed it.
Listen to the whole recording, then produce JSON with exactly these fields:

- tldr: 2-4 sentences capturing the heart of the message.
- scriptures: every Bible passage that was read or clearly referenced, formatted like
  "John 3:16-17 - one short line on how it was used". Only include passages actually
  mentioned; never invent references. Empty list if none.
- key_takeaways: 4-7 concise, concrete points from the sermon, in the order they were made.
- rhetorical_themes: 3-5 items describing HOW the message was delivered or argued:
  recurring metaphors and images, stories or illustrations, repeated phrases, emotional
  appeals, framing devices, tone shifts. Format each as "Theme - short explanation".

Be faithful to what was actually said. Skip announcements, offering appeals, and music
unless they are central to the message. Write in plain, neutral language."""


def summarize_with_gemini(audio: Path) -> dict:
    if not os.environ.get("GEMINI_API_KEY"):
        raise RuntimeError("GEMINI_API_KEY secret is not set (repo Settings > Secrets and variables > Actions)")
    client = genai.Client(api_key=os.environ["GEMINI_API_KEY"])

    ST.video_phase(0.38, "Uploading audio to Gemini")
    ST.say("Uploading audio to Gemini")
    uploaded = client.files.upload(file=str(audio), config={"mime_type": "audio/mp3"})
    try:
        while uploaded.state and uploaded.state.name == "PROCESSING":
            ST.video_phase(0.45, "Gemini is processing the audio")
            time.sleep(5)
            uploaded = client.files.get(name=uploaded.name)
        if uploaded.state and uploaded.state.name == "FAILED":
            raise RuntimeError("Gemini failed to process the uploaded audio.")

        last_err = None
        for attempt in range(1, 5):
            try:
                ST.video_phase(0.55 + 0.1 * (attempt - 1), f"Writing summary (attempt {attempt})")
                ST.say(f"Asking Gemini for the summary (attempt {attempt})")
                resp = client.models.generate_content(
                    model=GEMINI_MODEL,
                    contents=[uploaded, PROMPT],
                    config=types.GenerateContentConfig(
                        response_mime_type="application/json",
                        response_schema=ServiceSummary,
                        temperature=0.3,
                    ),
                )
                return json.loads(resp.text)
            except Exception as e:
                last_err = e
                wait = 30 * attempt
                code = getattr(e, "code", None)
                ST.say(f"Gemini error {code or ''}: {_short(e)}")
                if code in (400, 401, 403, 404):  # won't fix itself - don't waste retries
                    raise RuntimeError(f"Gemini rejected the request ({code}): {_short(e)}") from e
                ST.say(f"Retrying in {wait}s")
                time.sleep(wait)
        raise RuntimeError(f"Gemini failed after retries: {last_err}")
    finally:
        try:
            client.files.delete(name=uploaded.name)
        except Exception:
            pass


# --------------------------------------------------------------------------- #
# summaries.json helpers
# --------------------------------------------------------------------------- #
def load_summaries() -> dict:
    if SUMMARIES_FILE.exists():
        data = json.loads(SUMMARIES_FILE.read_text() or "{}")
        if isinstance(data, list):
            data = {"summaries": data}
        data.setdefault("summaries", [])
        return data
    return {"summaries": []}


TITLE_DATE = re.compile(r"(?<!\d)(\d{1,2})[-/.](\d{1,2})[-/.](\d{4}|\d{2})(?!\d)")


def _from_title(title: str | None) -> tuple[date, str | None] | None:
    """Titles look like '12-16-26 Wed'. Returns (service date, 'morning'|'night'|None)."""
    m = TITLE_DATE.search(title or "")
    if not m:
        return None
    mo, d, y = int(m.group(1)), int(m.group(2)), int(m.group(3))
    y += 2000 if y < 100 else 0
    try:
        day = date(y, mo, d)
    except ValueError:
        return None
    t = (title or "").lower()
    if re.search(r"\b(am|a\.m\.|morning)\b", t):
        part = "morning"
    elif re.search(r"\b(pm|p\.m\.|night|evening)\b", t):
        part = "night"
    else:
        part = None
    return day, part


def service_date_and_label(info: dict) -> tuple[str, str]:
    """Work out the service date and name.

    The title (e.g. '12-16-26 Wed') is trusted first because Vimeo's timestamp is
    usually the upload/creation time, which can be days off. The timestamp is only
    a fallback (and is used to split Sunday into morning vs night when the title
    doesn't say)."""
    ts = info.get("timestamp") or info.get("release_timestamp")
    ts_dt = datetime.fromtimestamp(ts, tz=LOCAL_TZ) if ts else None
    if ts_dt is None and info.get("upload_date"):
        ts_dt = datetime.strptime(info["upload_date"], "%Y%m%d").replace(hour=12, tzinfo=LOCAL_TZ)

    parsed = _from_title(info.get("title"))
    if parsed:
        day, part = parsed
        if part is None and ts_dt is not None and ts_dt.date() == day:
            part = "night" if ts_dt.hour >= 15 else "morning"
    else:
        dt = ts_dt or datetime.now(LOCAL_TZ)
        if dt.hour < 6:  # stamped after midnight: belongs to the evening before
            dt -= timedelta(days=1)
            part = "night"
        else:
            part = "night" if dt.hour >= 15 else "morning"
        day = dt.date()

    if day.weekday() == 6:
        label = {"morning": "Sunday Morning Service", "night": "Sunday Night Service"}.get(part, "Sunday Service")
    elif day.weekday() == 2:
        label = "Wednesday Night Service"
    else:
        label = "Special Service"  # a one-off / random preaching
    return day.strftime("%Y-%m-%d"), label


def peek_info(url: str, cookiefile: Path | None) -> dict | None:
    """Fetch a video's metadata (no download) so we can read its date."""
    opts = {"quiet": True, "no_warnings": True, "skip_download": True, "noplaylist": True,
            "http_headers": {"Referer": "https://vimeo.com/"}}
    if cookiefile:
        opts["cookiefile"] = str(cookiefile)
    try:
        return extract_with_fallback(url, opts, False)
    except Exception as e:
        ST.say(f"Couldn't read details for {url.rsplit('/', 1)[-1]}: {type(e).__name__}")
        return None


def process_video(video_url: str, cookiefile: Path | None, data: dict) -> bool:
    """Summarize one video. Returns True if a new summary was added."""
    video_id = video_id_from_url(video_url)
    if any(s.get("id") == video_id for s in data["summaries"]) and not FORCE:
        ST.say(f"{video_id}: already summarized, skipping")
        return False

    ST.say(f"{'Re-running' if FORCE else 'New'} video {video_id}")
    ST.video_phase(0.02, "Downloading audio")
    result = download_audio(video_url, cookiefile)
    if result is None:
        ST.say("Video is live or unavailable right now - will retry next run")
        return False
    audio, info = result

    summary = summarize_with_gemini(audio)
    ST.video_phase(0.97, "Saving summary")
    date, label = service_date_and_label(info)

    entry = {
        "id": video_id,
        "date": date,
        "service": label,
        "title": info.get("title") or f"{label} - {date}",
        "video_url": video_url,
        **summary,
    }
    # Replace on re-run, and let a full upload replace a live recording of the same service.
    data["summaries"] = [
        s for s in data["summaries"]
        if s.get("id") != video_id
        and not (s.get("live") and s.get("date") == date and s.get("service") == label)
    ]
    data["summaries"].insert(0, entry)
    data["summaries"].sort(key=lambda s: (s.get("date", ""), s.get("id", "")), reverse=True)
    SUMMARIES_FILE.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    ST.say(f"Saved {label} summary for {date}")
    audio.unlink(missing_ok=True)
    return True


def process_source(src: dict, idx: int, cookies: list[dict], cookiefile: Path | None, data: dict) -> None:
    ST.begin_source(idx, src["name"])
    scan = max(LATEST_COUNT, 15) if TARGET_DATE else LATEST_COUNT
    urls = find_video_urls(src["url"], src["name"], cookies)[:scan]
    done_ids = {s.get("id") for s in data["summaries"]}

    if TARGET_DATE:
        # Manual "check this day" run: read each recent video's date, keep the matches.
        plan = []
        for n, u in enumerate(urls):
            ST.set_step(f"Checking video dates ({n + 1}/{len(urls)})")
            info = peek_info(u, cookiefile)
            if not info:
                continue
            day, _ = service_date_and_label(info)
            if day != TARGET_DATE:
                continue
            if FORCE or video_id_from_url(u) not in done_ids:
                plan.append(u)
            else:
                ST.say(f"{video_id_from_url(u)}: {TARGET_DATE} is already summarized (use re-run to redo it)")
        ST.say(f"{len(plan)} video(s) to do for {TARGET_DATE}")
    else:
        plan = [u for u in urls if video_id_from_url(u) not in done_ids]
        ST.say(f"Checked {len(urls)} newest videos: {len(plan)} new, {len(urls) - len(plan)} already done")

    ST.src_total, ST.src_done = len(plan), 0
    for n, url in enumerate(plan):
        added = process_video(url, cookiefile, data)
        ST.video_finished(added)
        if added and n < len(plan) - 1:
            ST.set_step("Pausing 65 s (Gemini free-tier rate limit)")
            time.sleep(65)


def gemini_selftest() -> int:
    """Quick check of the Gemini key/model without downloading anything."""
    key = os.environ.get("GEMINI_API_KEY", "")
    ST.say(f"Gemini key present: {bool(key)} (length {len(key)})")
    try:
        client = genai.Client(api_key=key)
        names = sorted(
            m.name.replace("models/", "") for m in client.models.list()
            if "flash" in (m.name or "") and "generateContent" in (getattr(m, "supported_actions", None) or ["generateContent"])
        )
        ST.say("Flash models available to this key: " + ", ".join(names)[:600])
        ST.say(f"Testing model: {GEMINI_MODEL}")
        resp = client.models.generate_content(model=GEMINI_MODEL, contents="Reply with the single word: ok")
        ST.say(f"Gemini replied: {(resp.text or '').strip()[:60]}")
        return 0
    except Exception as e:
        ST.say(f"Gemini error {getattr(e, 'code', '')}: {_short(e)}")
        return 1


def run() -> int:
    if os.environ.get("GEMINI_TEST", "").lower() == "true":
        return gemini_selftest()
    if not os.environ.get("GEMINI_API_KEY"):
        ST.say("WARNING: GEMINI_API_KEY secret is not set - will check Vimeo but cannot summarize")

    cookies = load_cookies()
    cookiefile = write_netscape(cookies, WORK_DIR / "cookies.txt")
    data = load_summaries()

    # Manual one-off: summarize exactly this video.
    if VIDEO_URL:
        url = VIDEO_URL.split("?")[0].rstrip("/")
        ST.n_sources = 1
        ST.begin_source(0, "manual")
        ST.src_total = 1
        ST.video_finished(process_video(url, cookiefile, data))
        return 0

    failures = 0
    for idx, src in enumerate(SOURCES):
        try:
            process_source(src, idx, cookies, cookiefile, data)
        except Exception as e:  # one failing source must not block the others
            failures += 1
            ST.say(f"ERROR in {src['name']}: {e}")
    return 1 if failures else 0


def main() -> int:
    ST.say("Run started")
    ST.publish(force=True)
    rc = 1
    try:
        rc = run()
    except Exception as e:
        ST.say(f"ERROR: {e}")
    ST.finish(error=rc != 0)
    return rc


if __name__ == "__main__":
    sys.exit(main())
