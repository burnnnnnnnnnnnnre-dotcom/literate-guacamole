# Church of the Open Bore

> **Hi, I'm a young gay guy, and yes, I vibe-coded this. Sorry!**
>
> I know, I know. I didn't want to sink time into learning a whole new set of skills for one tiny app I'll use a few times a week, so I let an AI write it. If the code is messy or weird, that's why. Please be kind.
>
> **Why this exists:** I go to a pretty conservative church, and honestly it's a conservative hellhole and I hate it. This app writes up each service for me so I can keep up without having to sit through every minute of it. That's the whole story.

---

Automatic summaries of the weekly Vimeo livestream, shown in a dark-mode Android app. Free to run.

## One-time setup

1. Create a **public** GitHub repo and push this folder to `main`.
2. Repo → Settings → Secrets and variables → Actions → add:
   - `GEMINI_API_KEY` – free key from https://aistudio.google.com/apikey
   - `FB_COOKIES` – your Vimeo cookies, exported from a logged-in browser
     (Cookie-Editor → Export → JSON, or a Netscape `cookies.txt`). Optional if the page is public.
3. Repo → Settings → Actions → General → Workflow permissions → **Read and write**.
4. In `app/lib/main.dart`, replace `YOUR_GITHUB_USERNAME` / `YOUR_REPO_NAME` in `kSummariesUrl`, and commit.
5. Run **Summarize Service** manually once (Actions tab → Run workflow) to test.
6. After the **Build APK** run finishes, download `church-of-the-open-bore-apk` from the run's Artifacts, unzip, and install `app-release.apk` on your phone.

## Schedule

| Service | Starts / ends (ET) | Checked |
|---|---|---|
| Sunday morning | 10:45 AM / ~12:30 PM | Sunday ~2 PM |
| Sunday night | ~6 PM / ~8 PM | Sunday 9-11 PM |
| Wednesday night | 7:00 PM / ~8:45 PM | Wednesday 9-11 PM |

Every check looks at **both** Vimeo pages (the event page and `vimeo.com/channels/cod`) for anything new, so nothing is tied to a particular source. Each video is named from when it was streamed: Sunday before 3 PM is the morning service, Sunday evening is the night service, Wednesday is the Wednesday night service, and any other day is a "Special Service". GitHub cron is UTC and ignores daylight saving, so each check has two lines (EST and EDT). Videos are de-duplicated by ID and live streams are skipped, so the second line is a harmless retry.

## Calendar tab

Toggle between **Services** (Sundays morning and night plus Wednesdays, with a check mark or "missing" for each) and **Full month**. Tap a day to read its summaries. From there you can start a run for that day, re-run a day that already has a summary, or paste a Vimeo link for a one-off preaching. Starting a run from the phone needs a GitHub token with only **Actions: Read and write** on this repo; paste it via the key icon (it is stored on the phone only).

## Console tab

The app's **Console** tab shows the background job live: a progress bar, the current step (downloading, uploading to Gemini, writing the summary) and a log. While a run is active the job publishes `status.json` to a separate `status` branch (a single force-pushed commit, so main's history stays clean) and the app refreshes it every 5 seconds. If the job stalls or fails, the tab says so and links to the full GitHub log.

## Catching a missed day

Every run checks the newest 3 videos on each source and skips ones already summarized, so a missed service is picked up automatically by the next run. To go further back, or grab one specific video, open the repo's **Actions** tab, choose **Summarize Service**, tap **Run workflow**, and either raise `count` (e.g. 10) or paste a Vimeo video link into `video_url`. (On a phone, switch the browser to Desktop site to see the button.)

## If the scraper finds no videos

The failed run uploads a `debug` artifact (one set per source) with a screenshot and every link it saw. Check that your cookies are current and tweak `VIDEO_PATTERNS` in `summarize.py` if Vimeo's URLs differ.
