# Aidoku+

my fork of [Aidoku](https://github.com/Aidoku/Aidoku). i wanted one app where
my own server does the downloading and archiving, and the app just reads.
stock aidoku couldn't do that with sumidoku, so this happened.

it installs as a separate app (`com.jsugijoto.aidoku`, shows up as Aidoku+)
so it can sit next to stock aidoku without touching its library.

## what's different from upstream

### sumidoku source, built in

point it at a [Sumidoku](https://github.com/Sumidoku/Sumidoku) server
(mine runs on a raspberry pi) and every source installed on the server
becomes a tab. no .aix importing, no 17 listing tabs.

- one tab per server source, with that source's real sort orders as filters
- search with a source picker, or all sources at once. full per-source
  filters (genres, status, ratings, etc) once you pick a source
- hide 18+ and english only toggles, both on by default. hide 18+ also
  hides whole primarily-nsfw sources and pushes genre/rating exclusions
  to the server where the source supports it
- opening a series adds it to the server library, so the server
  auto-snapshots new chapters as cbz. reading streams from the server,
  downloaded copies when they exist. progress writes back
- server settings in the app: global settings plus a page per source,
  written back to the pi. login/captcha webviews in-app too (comix
  turnstile included, no safari trip)
- download to server button: all / unread / latest 10 / custom range /
  pick chapters. queues oldest first. live progress view, badges on
  chapter rows, banner on the series page
- categories from the server, mirrored into the app library
- upcoming chapters: expected next chapter date per library series,
  from release cadence. overdue ones say so
- duplicates view: same series from multiple sources, duplicate
  chapters from reuploads. nothing removed without a confirm tap
- merged listings: same series across sources becomes one chapter list,
  union by chapter number, each chapter badged with its source. handy
  when one source is behind or dmca'd. unlink in home > merged series
- smarter chapter reads: continue opens first unread, reading combined
  ch3 marks 3.1/3.2 read and vice versa, in the app and on the server
- locked chapters (mangadex dmca removals) are labeled unavailable and
  tapping one jumps to an unlocked merged copy if there is one. they
  can't actually be unlocked, the pages are gone
- loading is cached hard: home/tabs render from disk and refresh behind,
  slow sources time out per row instead of holding the whole tab

### page translation

ocr on device (vision), translate with your own google cloud or deepl
key, english pills over the bubbles. tap to toggle original.

- per page button, auto-translate toggle, or translate whole chapter
  from the reader navbar with progress + cancel
- cached per page, re-reads are free. already-translated pages just
  show translated
- quota shown in settings (used / 500k google free tier, reset date)
  and it warns before anything would cross the free quota instead of
  silently billing. chapter translation stops at the boundary
- key goes in settings > translation, stored on device. google free
  tier is 500k chars/month renewing, deepl free is 1m one time

everything else is upstream aidoku: no ads, cbz local reading,
komga/kavita/suwayomi built-ins, wasm sources, downloads, trackers
(anilist etc), ocr dictionary lookup.

## install

i sideload with [BariStore](https://barismd.github.io/BariStore/).
add this source url in baristore and install Aidoku+ from it:

```
https://github.com/jsugijoto/Aidoku/releases/latest/download/apps.json
```

updates show up there too. version is `0.9.<build>` so baristore
doesn't confuse builds. ipas are also on the releases page if you
use something else.

first run: browse tab > add source > sumidoku, put your server url
(e.g. `http://100.x.x.x:3000` over tailscale), login only if your
server has auth on.

## building

pushes to main build on my macbook (self-hosted runner, label
`aidoku-mac`) because github's xcode-27 runners basically never
picked up jobs. workflow archives unsigned, publishes a release
with the ipa + apps.json. needs xcode 27, upstream uses ios 27
swiftui stuff.

perf checks: `scripts/perf-sumidoku.py` benchmarks the server
endpoints the app hits, `AidokuTests/SumidokuPerfTests.swift` has
hot-path benchmarks (title normalization, adult filter, chapter
union). server-local endpoints should be ~rtt, anything slower is
a source scrape.

## credit / license

all credit for the actual app goes to upstream
[Aidoku](https://github.com/Aidoku/Aidoku) by Skittyblock and
contributors. this is just my personal fork, not affiliated.

same license as upstream: GPLv3 (see LICENSE), translations
Apache 2.0. upstream CLA note still applies if you contribute
back there.
