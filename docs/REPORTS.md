# Usage and crash reports

A kiosk can tell the developers how many kiosks run, which versions they use and
where the app fails. The project's own code does this. There is no Firebase and
no other analytics library.

> [!NOTE]
> `tv-host/reports-url.js` holds the address for the reports:
> `https://reports.churchservicetimer.com/v1`. Releases up to 2026.12.2700-beta
> have none, so they send nothing. A build with an empty address also hides the settings.

## Choices

| Setting | At first | Sends |
| --- | --- | --- |
| **Share anonymous usage** | On | Up to one report a day |
| **Send crash reports** | Off | Up to five reports a day, only after a failure |

An administrator changes them under **Help improve Service Timer**:

- Linux: **Settings**, **This computer**.
- Windows and Mac, kiosk or remote: **Accounts**.
- Phone app: **Settings**, **Production tools**. Use this for Apple TV and Android TV.

A change applies at once. A kiosk without an administrator sends nothing. If a
report does not arrive, the kiosk tries again after an hour. Android TV waits
until no timer is loaded.

## What a report holds

| Field | Example | In |
| --- | --- | --- |
| Kind of kiosk | `linux`, `windows`, `mac`, `appletv`, `androidtv` | Both |
| App version | `2026.12.2700` | Both |
| System and its version | `ubuntu 24.04` | Both |
| Language of the kiosk | `en` or `es` | Usage |
| Services loaded since the last report | `2` | Usage |
| Number of TVs that follow the kiosk | `1` | Usage |
| Planning Center connected, cues saved, one controller at a time | Yes or no | Usage |
| Where in the program it failed | `TypeError`, `load:12:345` | Crash |

A report never holds the name of a church, person, service or device, an account, a
network address, or an error message. It has no number that recognizes the same
kiosk again, so two reports cannot be linked.

If crash reports are off, the app deletes what a crash left on the kiosk at the
next start. A crash from before someone allowed the reports is never sent.

Each platform keeps the place of a crash in its own way:

| Platform | Code | Holds |
| --- | --- | --- |
| Linux | `linux/src/host/crash.rs` | Source file and line of a panic |
| Windows | `windows/ServiceTimer.Core/Host/CrashFile.cs` | Error types and method names |
| Mac, Apple TV | `apple/Host/CrashLog.swift` | Signal number, then addresses in the app |
| Android TV | `CrashFile.java` | Error types, methods and lines |
| All | `server/reports.js` | Errors in the shared logic while it answers an app, as function, line and column of the bundle |

Read Apple addresses with the `.dSYM` of the same version:
`atos -o ServiceTimer.app.dSYM/Contents/Resources/DWARF/ServiceTimer 0000000100000d8c`.
Addresses outside the app belong to the system.

The phone and watch apps, the App Clip and the two remotes send nothing themselves.

## The receiver

`cloudflare/reports/` is a Cloudflare Worker. It takes `POST /v1` with JSON up to
12 KB, checks every field and writes one row to Workers Analytics Engine.
Cloudflare deletes the rows after three months. The Worker keeps no request
logs. It uses the network address of a kiosk only to limit how many requests
arrive in a minute.

Anyone can send made-up reports to a public address. Do not treat the numbers as
exact.

### Publish a change

It runs at `reports.churchservicetimer.com`. The owner decides when to publish a change.

1. Set `CLOUDFLARE_ACCOUNT_ID` to the account that has the domain.
2. In `cloudflare/reports`, run `npx wrangler deploy`.

Kiosks keep the address of their release, so never move it. Someone who runs their
own copy changes the address in `wrangler.jsonc` and in `tv-host/reports-url.js`.

Before the first release with reports, update the privacy answers in App Store
Connect and Google Play: anonymous usage and crash data, not linked to a person
and not used for tracking.

To stop all kiosks, delete the Worker. They go on without it.

### Read the reports

Make a Cloudflare API token with **Account Analytics: Read**, then:

```sh
curl "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT/analytics_engine/sql" \
  -H "Authorization: Bearer $TOKEN" --data "$QUERY"
```

Kiosks for each day, kind and version:

```sql
SELECT toStartOfInterval(timestamp, INTERVAL '1' DAY) AS day, blob1 AS app, blob2 AS version,
  SUM(_sample_interval) AS kiosks, SUM(_sample_interval * double2) AS services
FROM service_timer_usage GROUP BY day, app, version ORDER BY day DESC
```

The most common crashes:

```sql
SELECT blob1 AS app, blob2 AS version, blob5 AS place, SUM(_sample_interval) AS crashes
FROM service_timer_crashes GROUP BY app, version, place ORDER BY crashes DESC LIMIT 50
```

| Column | Usage | Crashes |
| --- | --- | --- |
| `blob1` to `blob3` | Kind, version, system | Kind, version, system |
| `blob4` | Language | `app` or `host` (shared logic) |
| `blob5` | | Place |
| `double1` | Always 1 | Always 1 |
| `double2`, `double3` | Services, TVs | |
| `double4` to `double6` | Planning Center, cues, one controller | |

## Change it

`server/reports.js` decides what is sent and when. A new field needs a rule in
`cloudflare/reports/worker.mjs`, a row in the table above and a test in
`test/reports.test.js`. The app names the address once at the start, with
`TVNative.call('reports')`, and the native code then allows only that one besides
Planning Center. Test builds with synthetic data show the settings and never
send anything.
