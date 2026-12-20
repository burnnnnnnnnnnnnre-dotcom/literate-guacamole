# Church of the Open Bore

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

| Service | Vimeo source | Time (ET) | Summary runs |
|---|---|---|---|
| Sunday morning | event page | starts 10:45 AM, ends ~12:30 PM | Sunday 9-11 PM ET |
| Sunday night | `vimeo.com/channels/cod` | about 6-8 PM | Sunday 9-11 PM ET |
| Wednesday night | event page | starts 7:00 PM, ends ~8:45 PM | Wednesday 9-11 PM ET |

GitHub cron is UTC and ignores daylight saving, so each night has two cron lines (one covers EST, one EDT). Every run checks both Vimeo sources; videos are de-duplicated by ID and live streams are skipped, so the second run is a harmless retry. Edit the `cron` lines in `.github/workflows/summarize.yml` to change times.

## Console tab

The app's **Console** tab shows the background job live: a progress bar, the current step (downloading, uploading to Gemini, writing the summary) and a log. While a run is active the job publishes `status.json` to a separate `status` branch (a single force-pushed commit, so main's history stays clean) and the app refreshes it every 5 seconds. If the job stalls or fails, the tab says so and links to the full GitHub log.

## Catching a missed day

Every run checks the newest 3 videos on each source and skips ones already summarized, so a missed service is picked up automatically by the next run. To go further back, or grab one specific video, open the repo's **Actions** tab, choose **Summarize Service**, tap **Run workflow**, and either raise `count` (e.g. 10) or paste a Vimeo video link into `video_url`. (On a phone, switch the browser to Desktop site to see the button.)

## If the scraper finds no videos

The failed run uploads a `debug` artifact (one set per source) with a screenshot and every link it saw. Check that your cookies are current and tweak `VIDEO_PATTERNS` in `summarize.py` if Vimeo's URLs differ.
