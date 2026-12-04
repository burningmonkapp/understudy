# UNDERSTUDY — HANDOVER

Camera media offload, mirror check and reports for DITs (working name; an OffShoot Pro / Silverstack
rival). One read, N verified writes; ASC MHL v2.0; CODEX/HDE handling; MIRROR CHECK that catches files
copied by hand onto one drive and not the others. The master index of all Burning Monk apps is on Davo's
Mac at `~/Downloads/z HOT APPS/BURNING-MONK-HANDOVER.md`.

## Where it is
- `https://github.com/burningmonkapp/understudy`, branch `main`. Not on the Mac as a source folder.
- **The repo is currently PUBLIC.** Make it private unless that's intended.
- Version **0.1.0** (`understudyVersion` in Sources/UnderstudyCore/Model.swift).

## Stack and layout
Swift 5.9+/SwiftUI, macOS 13+, universal. Engine builds and tests on macOS and Linux.

    Sources/UnderstudyCore/   engine: offload, hashing, ASC MHL, CODEX, mirror check, repair, reports
    Sources/CXXHash/          official xxHash C source (BSD-2)
    Sources/understudy/       CLI (offload | mirror | repair | hash); usage at the top of main.swift
    Tests/UnderstudyCoreTests
    app/                      SwiftUI app (its own Package.swift)
    macos/make_app.sh         builds build/Understudy.app with the CLI inside as understudy-cli
    .github/workflows/build.yml

## Build, test, CI
    ./macos/make_app.sh            # build/Understudy.app (ad-hoc signed)
    ./macos/make_app.sh --install  # also copies to /Applications
    swift test                     # engine tests
GitHub Actions (macos-15) builds the app, runs the tests, offloads onto real HFS+ disk images and checks
the result with the ASC's `ascmhl` reference tool, then runs an in-app self-test with screenshots.
Artifact: `Understudy-macos.zip`. No Developer ID signing step yet.

## Identity and runtime
Bundle ID `me.hotmags.understudy`. Records and reports: `~/Library/Application Support/Understudy/Records`.

## Third parties
xxHash (BSD-2, `third_party/xxHash-LICENSE`); ASC MHL format followed, no ASC code (ascmhl used in CI
only); CODEX handling follows CODEX's public developer guide, no CODEX code. See NOTICE.md.

## Known gaps
- QuickTime start timecode not read yet.
- PDF export is one tall page, not A4 pages.
- Windows assume 1180 px or wider.
- No MXF/R3D/BRAW/ARRIRAW metadata or thumbnails (need ARRI/RED/Blackmagic SDKs; HDE via a CODEX
  partner agreement).
- Not yet tried with real cards, CODEX Compact Drives or spinning disks.
- Planned links to Gradeline, Rollcall, Lazarus, RUSHES etc. not built.
- Release signing/notarisation step to add (follow Gradeline's `--release` pattern).
