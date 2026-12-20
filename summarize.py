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
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from google import genai
from google.genai import types
from playwright.sync_api import sync_playwright
from pydantic import BaseModel
from yt_dlp import YoutubeDL
from yt_dlp.utils import match_filter_func

# Each source is a Vimeo page whose newest video gets summarized.
#  - The event page carries the Sunday morning and Wednesday night services
#    (labelled automatically from the day of the week).
#  - The channel carries the separate Sunday night service.
SOURCES = [
    {
        "name": "event",
        "url": os.environ.get("TARGET_URL", "https://vimeo.com/event/5071985").rstrip("/"),
        "label": None,
    },
    {
        "name": "sunday-night",
        "url": os.environ.get("NIGHT_URL", "https://vimeo.com/channels/cod").rstrip("/"),
        "label": "Sunday Night Service",
    },
]
# How many of the newest videos to check per source on every run. Anything already
# summarized is skipped, so a missed service gets picked up automatically by the
# next run. Raise it from the manual "Run workflow" form to backfill further.
LATEST_COUNT = max(1, int(os.environ.get("LATEST_COUNT") or 3))
# Optional: summarize one specific video URL instead (manual runs only).
VIDEO_URL = (os.environ.get("VIDEO_URL") or "").strip()
GEMINI_MODEL = "gemini-2.5-flash"
SUMMARIES_FILE = Path("summaries.json")
WORK_DIR = Path(".work")
DEBUG_DIR = Path("debug")
LOCAL_TZ = ZoneInfo("America/New_York")

WORK_DIR.mkdir(exist_ok=True)
DEBUG_DIR.mkdir(exist_ok=True)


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
                print(f"Found {len(urls)} videos; newest: {urls[0]}")
                return urls

        browser.close()
    raise RuntimeError(
        f"[{tag}] No video links found at {target}. Check the 'debug' artifact (screenshots + link list) "
        "from this workflow run, and your FB_COOKIES secret."
    )


# --------------------------------------------------------------------------- #
# Step 2: download audio
# --------------------------------------------------------------------------- #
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
    }
    if cookiefile:
        opts["cookiefile"] = str(cookiefile)

    (WORK_DIR / "audio.mp3").unlink(missing_ok=True)
    with YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=True)

    audio = WORK_DIR / "audio.mp3"
    if not info or not audio.exists():
        return None
    print(f"Downloaded audio: {audio.stat().st_size / 1_000_000:.1f} MB")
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
    client = genai.Client(api_key=os.environ["GEMINI_API_KEY"])

    print("Uploading audio to Gemini...")
    uploaded = client.files.upload(file=str(audio), config={"mime_type": "audio/mp3"})
    try:
        while uploaded.state and uploaded.state.name == "PROCESSING":
            time.sleep(5)
            uploaded = client.files.get(name=uploaded.name)
        if uploaded.state and uploaded.state.name == "FAILED":
            raise RuntimeError("Gemini failed to process the uploaded audio.")

        last_err = None
        for attempt in range(1, 5):
            try:
                print(f"Generating summary (attempt {attempt})...")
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
                print(f"  Gemini error: {e}. Retrying in {wait}s...")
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


def service_date_and_label(info: dict, forced_label: str | None = None) -> tuple[str, str]:
    ts = info.get("timestamp") or info.get("release_timestamp")
    if ts:
        dt = datetime.fromtimestamp(ts, tz=LOCAL_TZ)
    elif info.get("upload_date"):
        dt = datetime.strptime(info["upload_date"], "%Y%m%d").replace(tzinfo=LOCAL_TZ)
    else:
        dt = datetime.now(LOCAL_TZ)
    # A Wednesday-night recording can be stamped after midnight (Thursday);
    # shifting back 6 hours keeps it on the day the service actually happened.
    dt = dt - timedelta(hours=6)
    label = forced_label or {6: "Sunday Service", 2: "Wednesday Night Service"}.get(dt.weekday(), "Service")
    return dt.strftime("%Y-%m-%d"), label


# --------------------------------------------------------------------------- #
def process_video(video_url: str, forced_label: str | None, cookiefile: Path | None, data: dict) -> bool:
    """Summarize one video. Returns True if a new summary was added."""
    video_id = video_id_from_url(video_url)
    if any(s.get("id") == video_id for s in data["summaries"]):
        print(f"  {video_id}: already summarized, skipping.")
        return False

    print(f"  {video_id}: summarizing {video_url}")
    result = download_audio(video_url, cookiefile)
    if result is None:
        print("  Video is live or unavailable right now. Will try again next run.")
        return False
    audio, info = result

    summary = summarize_with_gemini(audio)
    date, label = service_date_and_label(info, forced_label)

    entry = {
        "id": video_id,
        "date": date,
        "service": label,
        "title": info.get("title") or f"{label} - {date}",
        "video_url": video_url,
        **summary,
    }
    data["summaries"].insert(0, entry)
    data["summaries"].sort(key=lambda s: (s.get("date", ""), s.get("id", "")), reverse=True)
    SUMMARIES_FILE.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    print(f"  Saved summary for {date} ({label}).")
    audio.unlink(missing_ok=True)
    return True


def process_source(src: dict, cookies: list[dict], cookiefile: Path | None, data: dict) -> None:
    urls = find_video_urls(src["url"], src["name"], cookies)[:LATEST_COUNT]
    for n, url in enumerate(urls):
        added = process_video(url, src["label"], cookiefile, data)
        if added and n < len(urls) - 1:
            time.sleep(65)  # stay under Gemini's free-tier per-minute token limit


def main() -> int:
    if not os.environ.get("GEMINI_API_KEY"):
        print("GEMINI_API_KEY is not set.", file=sys.stderr)
        return 1

    cookies = load_cookies()
    cookiefile = write_netscape(cookies, WORK_DIR / "cookies.txt")
    data = load_summaries()

    # Manual one-off: summarize exactly this video.
    if VIDEO_URL:
        url = VIDEO_URL.split("?")[0].rstrip("/")
        label = SOURCES[1]["label"] if "/channels/" in url else None
        print(f"Manual run for {url}")
        process_video(url, label, cookiefile, data)
        return 0

    failures = 0
    for src in SOURCES:
        print(f"\n=== {src['name']}: {src['url']} ===")
        try:
            process_source(src, cookies, cookiefile, data)
        except Exception as e:  # one failing source must not block the others
            failures += 1
            print(f"ERROR in {src['name']}: {e}", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
