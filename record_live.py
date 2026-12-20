"""
Live recorder - used when the church doesn't upload the video afterwards.

Opens the broadcast in a real (virtual-screen) browser like a viewer would, makes sure
it is playing and UNMUTED, captures the sound from a virtual sound card with ffmpeg,
stops when the broadcast ends, then summarizes the recording with Gemini and saves it
to summaries.json.

Needs (the workflow sets these up): xvfb, pulseaudio with a null sink called "rec", ffmpeg.
"""

import json
import os
import re
import signal
import subprocess
import sys
import time
from datetime import datetime

from playwright.sync_api import sync_playwright

import summarize as S

ST = S.ST
LIVE_URL = (os.environ.get("LIVE_URL") or S.SOURCES[0]["url"]).strip()
WAIT_MINUTES = int(os.environ.get("WAIT_MINUTES") or 30)   # how long to wait for it to go live
MAX_MINUTES = int(os.environ.get("MAX_MINUTES") or 170)    # hard cap on recording length
MONITOR = "rec.monitor"
AUDIO = S.WORK_DIR / "live.mp3"
FFLOG = S.WORK_DIR / "ffmpeg.log"

JS_STATE = """() => {
  const v = document.querySelector('video');
  if (!v) return null;
  return {t: v.currentTime, paused: v.paused, ended: v.ended, ready: v.readyState,
          muted: v.muted, vol: v.volume, live: v.duration === Infinity};
}"""
JS_UNMUTE = """() => {
  const v = document.querySelector('video');
  if (!v) return false;
  v.muted = false; v.volume = 1;
  const p = v.play(); if (p && p.catch) p.catch(() => {});
  return true;
}"""
CLICKS = ['[aria-label="Play"]', '[aria-label*="nmute" i]', 'button.play', '.vp-big-play-button']


def poke(page) -> None:
    """Press play / unmute everywhere (the player lives inside an iframe)."""
    for fr in page.frames:
        try:
            fr.evaluate(JS_UNMUTE)
        except Exception:
            pass
        for sel in CLICKS:
            try:
                if fr.locator(sel).count() > 0:
                    fr.locator(sel).first.click(timeout=800)
            except Exception:
                pass


def video_state(page) -> dict | None:
    for fr in page.frames:
        try:
            st = fr.evaluate(JS_STATE)
            if st:
                return st
        except Exception:
            pass
    return None


def measure_level() -> float | None:
    """Mean volume (dB) of what the virtual sound card is hearing right now."""
    try:
        r = subprocess.run(
            ["ffmpeg", "-nostdin", "-f", "pulse", "-i", MONITOR, "-t", "4",
             "-af", "volumedetect", "-f", "null", "-"],
            capture_output=True, text=True, timeout=40)
        m = re.search(r"mean_volume:\s*(-?[\d.]+) dB", r.stderr)
        return float(m.group(1)) if m else None
    except Exception:
        return None


def wait_for_live(page) -> bool:
    deadline = time.time() + WAIT_MINUTES * 60
    last_load, last_log, first = 0.0, 0.0, True
    while time.time() < deadline:
        if time.time() - last_load > 90:
            try:
                page.goto(LIVE_URL, wait_until="domcontentloaded", timeout=60_000)
            except Exception as e:
                ST.say(f"Page load problem: {type(e).__name__}")
            last_load = time.time()
            time.sleep(6)
            if first:
                first = False
                ST.say("Frames: " + ", ".join(f.url.split("?")[0][-50:] for f in page.frames[:5]))
                try:
                    body = re.sub(r"\s+", " ", page.inner_text("body"))[:220]
                    ST.say(f"Page says: {body}")
                except Exception:
                    pass
                page.screenshot(path=str(S.DEBUG_DIR / "live_00_loaded.png"))
        poke(page)
        a = video_state(page)
        time.sleep(4)
        b = video_state(page)
        if a and b and b["ready"] >= 2 and b["t"] > a["t"] + 1.5:
            ST.say(f"Broadcast is playing (live={b['live']}, muted={b['muted']})")
            return True
        left = int((deadline - time.time()) / 60)
        ST.set_step(f"Waiting for the broadcast to go live ({left} min left)")
        if time.time() - last_log > 60:
            last_log = time.time()
            ST.say(f"Not live yet. Player state: {b}")
        time.sleep(8)
    return False


def record(page) -> tuple[float, str]:
    """Record until the broadcast ends. Returns (seconds recorded, why it stopped)."""
    AUDIO.unlink(missing_ok=True)
    ff = open(FFLOG, "wb")
    proc = subprocess.Popen(
        ["ffmpeg", "-nostdin", "-y", "-nostats", "-loglevel", "info",
         "-f", "pulse", "-i", MONITOR,
         "-af", "silencedetect=n=-45dB:d=420",   # 7 minutes of silence = it's over
         "-ac", "1", "-ar", "16000", "-c:a", "libmp3lame", "-b:a", "48k", str(AUDIO)],
        stderr=ff)
    start = time.time()
    ST.say("Recording started")
    time.sleep(10)

    level = measure_level()
    ST.say(f"Audio level: {level} dB" if level is not None else "Audio level: could not measure")
    if level is None or level < -60:
        ST.say("Sound looks silent - pressing unmute/play again")
        poke(page)
        time.sleep(6)
        ST.say(f"Audio level after retry: {measure_level()} dB")
    page.screenshot(path=str(S.DEBUG_DIR / "live_01_recording.png"))

    last_t, last_change, last_poke, last_shot = -1.0, time.time(), time.time(), time.time()
    why = "unknown"
    while True:
        elapsed = time.time() - start
        ST.video_phase(0.1 + 0.7 * min(elapsed / (90 * 60), 1.0),
                       f"Recording live ({int(elapsed // 60):02d}:{int(elapsed % 60):02d})")

        if elapsed > MAX_MINUTES * 60:
            why = "reached the maximum recording length"
            break
        if proc.poll() is not None:
            why = "the recorder stopped unexpectedly"
            break

        st = video_state(page)
        if st and st["ended"]:
            why = "the broadcast ended"
            break
        t = st["t"] if st else -1.0
        if t != last_t:
            last_t, last_change = t, time.time()
        elif time.time() - last_change > 150:
            why = "the video stopped advancing (broadcast over?)"
            break

        try:
            log = FFLOG.read_text(errors="ignore")
            if log.rfind("silence_start") > log.rfind("silence_end"):
                why = "7 minutes of silence (broadcast over?)"
                break
        except Exception:
            pass

        if time.time() - last_poke > 60:   # keep it playing and unmuted
            last_poke = time.time()
            poke(page)
        if time.time() - last_shot > 600:
            last_shot = time.time()
            page.screenshot(path=str(S.DEBUG_DIR / "live_02_midway.png"))
        time.sleep(10)

    proc.send_signal(signal.SIGINT)
    try:
        proc.wait(timeout=40)
    except subprocess.TimeoutExpired:
        proc.kill()
    ff.close()
    return time.time() - start, why


def title_for(dt: datetime) -> str:
    """Same style the church uses, e.g. '12-20-26 Sun PM'."""
    return f"{dt.strftime('%m-%d-%y')} {dt.strftime('%a')} {'AM' if dt.hour < 15 else 'PM'}"


def run() -> int:
    ST.n_sources = 1
    ST.begin_source(0, "live")
    ST.src_total = 1

    now = datetime.now(S.LOCAL_TZ)
    day, label = S.service_date_and_label({"title": title_for(now)})
    data = S.load_summaries()
    if not S.FORCE and any(s.get("date") == day and s.get("service") == label for s in data["summaries"]):
        ST.say(f"Already have the {label} for {day} - nothing to record")
        return 0

    ST.say(f"Looking for a live broadcast ({label}, {day})")
    cookies = S.load_cookies()
    with sync_playwright() as p:
        browser = p.chromium.launch(
            headless=False,  # headed under xvfb so Chromium really outputs sound
            args=["--autoplay-policy=no-user-gesture-required", "--no-sandbox",
                  "--disable-blink-features=AutomationControlled"],
            ignore_default_args=["--mute-audio"],
        )
        ctx = browser.new_context(
            viewport={"width": 1280, "height": 720},
            user_agent=("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                        "(KHTML, like Gecko) Chrome/124.0 Safari/537.36"),
        )
        if cookies:
            ctx.add_cookies(cookies)
        page = ctx.new_page()

        ST.video_phase(0.03, "Waiting for the broadcast to go live")
        if not wait_for_live(page):
            page.screenshot(path=str(S.DEBUG_DIR / "live_99_notlive.png"))
            browser.close()
            ST.say(f"The broadcast did not go live within {WAIT_MINUTES} minutes")
            return 0

        started = datetime.now(S.LOCAL_TZ)
        seconds, why = record(page)
        page.screenshot(path=str(S.DEBUG_DIR / "live_03_end.png"))
        browser.close()

    ST.say(f"Recording stopped: {why}. Length {int(seconds // 60)} min")
    size = AUDIO.stat().st_size if AUDIO.exists() else 0
    if size < 200_000:
        ST.say("ERROR: the recording is empty - sound capture failed (see debug screenshots)")
        return 1
    ST.say(f"Recording saved ({size / 1_000_000:.1f} MB)")

    ST.video_phase(0.85, "Summarizing the recording")
    summary = S.summarize_with_gemini(AUDIO)

    title = title_for(started)
    day, label = S.service_date_and_label({"title": title})
    entry = {
        "id": f"live-{started.strftime('%Y%m%d-%H%M')}",
        "date": day,
        "service": label,
        "title": title,
        "video_url": LIVE_URL,
        "live": True,  # a later full upload of the same service replaces this entry
        **summary,
    }
    data = S.load_summaries()
    data["summaries"] = [s for s in data["summaries"]
                         if not (s.get("live") and s.get("date") == day and s.get("service") == label)]
    data["summaries"].insert(0, entry)
    data["summaries"].sort(key=lambda s: (s.get("date", ""), s.get("id", "")), reverse=True)
    S.SUMMARIES_FILE.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    ST.video_finished(True)
    ST.say(f"Saved {label} summary for {day}")
    return 0


def main() -> int:
    ST.say("Live recorder started")
    ST.publish(force=True)
    rc = 1
    try:
        rc = run()
    except Exception as e:
        ST.say(f"ERROR: {S._short(e)}")
    ST.finish(error=rc != 0)
    return rc


if __name__ == "__main__":
    sys.exit(main())
