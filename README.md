# BookMyShow Booking Watcher

PowerShell watcher for a specific BookMyShow movie, date, and cinema.

## What it does

- Opens the actual BookMyShow `buytickets` page in a real Edge browser session with remote debugging enabled.
- Reads the rendered page text through the Chrome DevTools Protocol.
- Checks whether a specific cinema appears in the rendered response.
- Triggers a Windows desktop notification and beep when booking opens.
- Can push the same alert to a phone through `ntfy` or any generic webhook endpoint.
- Persists state so the same opening does not alert repeatedly.

## Files

- `watch-bookmyshow.ps1` - watcher script
- `watch-bookmyshow-console.ps1` - small output window with stop button
- `bms.config.example.json` - config template

## Setup

1. Copy `bms.config.example.json` to `bms.config.json`.
2. Fill these values:
   - `watchMode`: `browser`
   - `eventCode`: movie code from the BookMyShow movie URL.
   - `regionCode`: city/region code such as `BANG`, `HYD`, `KOCHI`.
   - `dateCode`: target show date in `YYYYMMDD`.
   - `venuePattern`: cinema name substring to match.
    - `venueCode`: exact venue code if you want stricter matching.
   - `bookingPageUrl`: required.
   - `stopAfterFirstAlert`: exit immediately after an alert.
   - `repeatAlertsForSameMatch`: send alerts again even if the same venue match was already seen earlier.
   - `ntfy`: optional phone push config.
   - `webhook`: optional generic POST target.

If both `venuePattern` and `venueCode` are set, both must match.

## Run

```powershell
powershell -ExecutionPolicy Bypass -File .\watch-bookmyshow.ps1 -ConfigPath .\bms.config.json
```

Double-click launchers:

- [`start-bookmyshow-watcher.cmd`](/D:/kodeks/start-bookmyshow-watcher.cmd) starts the watcher from Explorer.
- [`start-bookmyshow-watcher-hidden.vbs`](/D:/kodeks/start-bookmyshow-watcher-hidden.vbs) starts it hidden with no visible terminal window.
- [`start-bookmyshow-console.vbs`](/D:/kodeks/start-bookmyshow-console.vbs) opens a small watcher window with live output and a `Stop Looking` button.

Single check:

```powershell
powershell -ExecutionPolicy Bypass -File .\watch-bookmyshow.ps1 -ConfigPath .\bms.config.json -RunOnce
```

List region codes:

```powershell
powershell -ExecutionPolicy Bypass -File .\watch-bookmyshow.ps1 -ListRegions
```

## Notes

- `eventCode` is the `ET...` identifier in the movie URL.
- `venuePattern` should be a stable cinema fragment, for example `PVR Phoenix` or `INOX Forum`.
- The watcher uses a dedicated Edge profile under `.edge-bms-profile`.
- If BookMyShow shows a browser challenge or login wall, clear it once in the opened Edge window. The watcher then reads that live tab.
- Raw HTTP scraping paths were left in the script as fallback code, but the working mode is browser-backed because BookMyShow blocks direct scripted requests.

## Phone Alerts

`ntfy`:

1. Install the `ntfy` app on the phone.
2. Pick a private topic name.
3. Subscribe to that topic in the app.
4. Set:

```json
"ntfy": {
  "enabled": true,
  "server": "https://ntfy.sh",
  "topic": "your-private-topic",
  "token": ""
}
```

Webhook:

- Set `webhook.enabled` to `true`.
- Set `webhook.url` to any endpoint that forwards to the phone, such as a personal automation endpoint.
- The script sends JSON with `title`, `message`, `movie`, `date`, `venue`, and `url`.
