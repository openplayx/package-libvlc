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
