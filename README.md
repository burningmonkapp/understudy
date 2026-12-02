# UNDERSTUDY

Camera media offload, mirror check and reports for DITs. A Burning Monk app (working name).

**Offload windows.** Open as many as you need (⌘N). Each window has its own source(s) and destinations and runs on its own. Every source file is read once; each chunk is checksummed and written to all destinations at the same time while the next chunk is read. Files are written under a temporary name, flushed to disk, given the source's date and renamed into place, then read back from each drive (bypassing the cache) and compared. Two windows feeding the same drive take turns file by file (Settings: files written to one drive at once).

**Checksums.** xxHash64, XXH3, XXH128, MD5, SHA-1 (optionally MD5 alongside). Optional second read of the source.

**ASC MHL.** Every offloaded folder on every drive gets an `ascmhl/` history with file, directory and root hashes and the chain file. Checked in CI with the ASC's reference tool (`ascmhl diff` and `ascmhl create` re-verify; directory and root hashes match it exactly). Re-running an offload adds a generation marked `verified`.

**CODEX.** Per the CODEX developer guide: waits for the VFS to finish building (`.codexvfs`), reads HDE files to end of file (they list as 0 bytes), estimates space from `codex.estimatedHDESize`, and reports `CRC ERROR:` lines from `/Library/Logs/Codex/vfs/`.

**MIRROR CHECK.** Are these drives exact copies? Runs before and after every offload and on demand (quick: names, sizes and ASC MHL records; deep: reads every file on every drive in parallel). It flags files that are on some drives but not others, grouped by folder, and says whether Understudy wrote them: a folder of sound rushes copied by hand onto a client drive shows as *only on CLIENT, not on MASTER — not written by Understudy*. Also size differences, files that changed since offload (naming the bad drive), and files with no offload record. One click copies what's missing across, verified and recorded.

**Reports.** One self-contained HTML per offload (sources, drives, mirror result, every clip with thumbnail, codec, resolution, fps, timecode, checksum and per-drive result), saved in `~/Library/Application Support/Understudy/Records`, plus PDF export.

**Command line.** `Understudy.app/Contents/MacOS/understudy-cli offload | mirror | repair | hash`. See the top of `Sources/understudy/main.swift`.

## Build

`./macos/make_app.sh` (Xcode 15+), or download `Understudy-macos.zip` from the latest Actions run. Ad-hoc signed: first open with right-click > Open.

`swift test` runs the engine tests (macOS or Linux).
