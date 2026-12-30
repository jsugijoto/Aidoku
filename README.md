# Aidoku+

A personal fork of [Aidoku](https://github.com/Aidoku/Aidoku) with a native
[Sumidoku](https://github.com/Sumidoku/Sumidoku) source and page translation.
The goal is one app for reading, with a self-hosted server handling source
browsing, downloads, and archiving.

Aidoku+ installs as a separate app (`com.jsugijoto.aidoku`) and can coexist
with the upstream app without sharing library data.

## Changes from upstream

### Native Sumidoku source

Connect to a Sumidoku server and each source installed on the server appears
as its own tab, with that source's sort orders available as filters.

- Search a single source or all sources at once, with full per-source
  filters (genre, status, rating, and similar) after selecting a source
- Opening a series adds it to the server library, where new chapters are
  archived automatically. Reading streams from the server and uses
  downloaded copies when available. Reading progress is written back
- Server settings are available in the app, including a settings page per
  source, with changes written back to the server. Web login flows,
  including captcha verification, open in an in-app web view
- Download chapters to the server (all, unread, latest, custom range, or a
  selection), queued oldest first, with live progress and per-chapter status
- Server categories, mirrored into the app library
- Upcoming chapters, with expected release dates estimated from each
  series' release cadence
- Duplicate detection for series added from multiple sources and for
  duplicate chapters, with removal only after confirmation
- Merged listings: the same series from multiple sources is combined into
  one chapter list, with each chapter labeled by its source. This helps
  when one source is behind or has missing chapters
- Continue reading opens the first unread chapter. Reading a combined
  chapter marks its split parts as read, and vice versa, in the app and
  on the server
- Unavailable chapters (for example, chapters removed from MangaDex) are
  labeled as such, and selecting one opens an available copy from another
  source when one exists
- Listings are cached on disk and refreshed in the background, and slow
  sources time out per row instead of delaying the whole screen

### Page translation

Pages can be translated in the reader using on-device OCR (Vision) and a
Google Cloud Translation or DeepL API key provided by the user. Translated
text is overlaid on the page and can be toggled against the original.

- Translate a single page or a whole chapter, with progress and cancel
- Translations are cached per page, so re-reading does not use quota
- Usage against the provider's free tier is shown in settings, with a
  warning before usage would exceed it
- The API key is entered in Settings and stored on the device

All other functionality is upstream Aidoku: local CBZ reading, Komga,
Kavita, and Suwayomi sources, WASM sources, downloads, trackers, and OCR
dictionary lookup.

## Installation

Aidoku+ is distributed for sideloading via
[BariStore](https://barismd.github.io/BariStore/). Add this source URL in
BariStore and install Aidoku+ from it:

```
https://github.com/jsugijoto/Aidoku/releases/latest/download/apps.json
```

Updates are published through the same source. Versions use the format
`0.9.<build>`. IPA files are also available on the releases page.

On first launch, add the Sumidoku source from the Browse tab and enter the
server URL (for example, a Tailscale address such as
`http://100.x.x.x:3000`). Login is only required if the server has
authentication enabled.

## Building

Pushes to `main` build on a self-hosted macOS runner (label `aidoku-mac`),
since GitHub-hosted Xcode 27 runners were not reliably available. The
workflow archives an unsigned build and publishes a release containing the
IPA and `apps.json`. Xcode 27 is required, as upstream uses iOS 27 SwiftUI
features.

Performance checks are in `scripts/perf-sumidoku.py`, which benchmarks the
server endpoints the app uses, and `AidokuTests/SumidokuPerfTests.swift`,
which covers hot paths such as title normalization and chapter merging.

## Credit and license

Credit for the application itself goes to upstream
[Aidoku](https://github.com/Aidoku/Aidoku) by Skittyblock and contributors.
This is a personal fork and is not affiliated with the upstream project.

Licensed under GPLv3, the same as upstream (see LICENSE). Translations are
Apache 2.0.
