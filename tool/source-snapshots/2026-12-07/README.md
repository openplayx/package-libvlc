# Native source changes saved on 2026-12-07

These patches preserve the current source changes in the five managed native
source caches. They include tracked modifications/deletions and new source
files, but exclude `.opx*` stamps and target-specific contrib build directories.
The latter contain generated output and downloaded dependency trees.

`manifest.json` records each upstream URL, exact base commit, patch checksum,
changed paths and post-image checksums. Each patch was checked, applied to a
plain temporary copy of its pinned base, and compared byte-for-byte (including
executable bits and symlink targets) with the source cache. No Git worktree was
created and the managed caches were not modified.

To inspect or recover a snapshot, prepare a plain source copy of the recorded
base commit, then run `git apply --check /path/to/the.patch` and
`git apply /path/to/the.patch` in that copy. The patches capture the state of the
source trees, including upstream patch series already applied by our build
scripts. They are an archival backup, **not** an additional series to apply on
top of an already patched build cache. Environment-specific build settings in
the script patches are also part of that saved state.

The normal build entry points and their existing patch recipes remain the
source of truth. Do not commit or push the managed cache repositories to their
VideoLAN upstreams. Patch context retains the corresponding upstream license;
this snapshot does not change the dependency revisions or licenses.

## Automatic replay validation

`python3 tool/verify_source_replay.py` replays the build source-preparation
commands against clean pinned temporary clones, then checks the 201 source
paths, idempotence and unexpected extra source changes. The archive is never
applied as part of that replay. A verified cpu-features input cache avoids any
network download; its relocated directory assignment is normalized for hashing.

The first check reproduced 197/201 paths: Android and Linux XCB recipes had
manual changes missing from `patch_vlc_contrib.py`. Those fixes are now in the
script. `replay-expectations.json` records one deliberate correction to the
Android XCB recipe: remove the malformed duplicate Python command while keeping
the valid tab expansion. All other paths retain their archival expectations.
The same file also records one existing Tiger/MSYS2 compatibility guard absent
from the historical Linux cache. It is an explicit additional expectation, not
an ignored unknown difference; 202 paths are checked in total. This records the
corrected build state without rewriting the historical backup.

The generated report lives at `build/source-replay-report.json`. Source replay
and Make recipe tests do not certify every platform's compiled native SDK.

Validated on 2026-12-07 after the XCB fix: 202/202 source-path checks passed
(201 archived paths plus the recorded Tiger recipe addition), repeated replay
was idempotent, and existing source caches were unchanged. The tool test suite
passed 23 tests with 6 Linux/Windows toolchain-dependent tests skipped on macOS.
