# Data preservation contract

The filesystem owners are:

- Backend project.write publishes editor, structural and history writes through commit. Missing-document restore also calls write.
- project.create publishes copied transfer resources. import_files owns resource imports.
- History owns undo and redo. Resource creation history does not establish exclusive dependency ownership.
- Explorer files.py owns creation, rename, copy, move and trash. safety.py supplies guarded rename and source retirement. journal.py records detached operations.

Validate revisions and structure before mutation. Reject ambiguous targets and preserve pending text. Publish new destinations exclusively. Displaced unexpected revisions must remain recoverable and be reported. Keep resources when ownership or references are uncertain. Confine import publication to a verified directory without following destination links. Preserve recovery data across interruption and restart. Prefer duplication when retirement cannot be verified.

Cooperating writers can coordinate. External programs can ignore locks, mutate open inodes, rename directory trees and delete recovery files. Directory descriptors pin objects and do not prevent an external rename. Filesystem synchronization is subject to storage guarantees. Multi-file operations provide recovery, with independently visible publication of each file.

## Publication and recovery

- Document updates use a directory lock for cooperating writers. Linux atomic exchange captures the actual displaced file. If an external writer wins the race after validation, Workbench reports a conflict and leaves the displaced revision in the reported `.qwb-write-*.tmp` file. The proposed revision can already be visible at the document path. The editor also saves pending text in its state recovery directory when possible.
- Multi-document edits sync before images before publishing. Rollback uses publication identity and expected bytes. A rejected write leaves no publication receipt. Rollback captures the current occupant before exclusively publishing the before image. If the occupant is unrelated, rollback attempts to put it back only into a vacant name and retains recovery copies. An interruption can leave the document name vacant with both revisions in adjacent `.qwb-write-*.tmp` files.
- Snapshot directories reject symbolic links in any component. If local recovery storage fails validation, the operation stops before changing the documents and saves before images in the per-course XDG state recovery directory when available. Reopening the course reports that directory. If both locations are unavailable, publication stops and the live documents remain the source of the before images. An independent directory move can make an already written copy inaccessible at its original path.
- After an interrupted operation, compare live documents, before images and displaced files before retrying. Copy these files to fresh names before reconciling changes. No automatic replay or cross-file commit marker exists. Undo history remains session-local.
- Imports use exclusive publication relative to a pinned directory opened without following symlinks below the authorized root. Transfer copies are staged before publication. Undo keeps previously copied resources and their declarations because other documents or code may use them. Redo checks retained bytes.
- Explorer reports a cross-filesystem move as a completed copy with the original retained. Independent writers can replace either side between filesystem calls. Verify the copy before removing the source. Same-filesystem moves still use guarded rename.

These guarantees assume ordinary local Linux filesystem semantics. Build and qualification cover the targeted backend paths. Privileged writers, arbitrary changes through open file descriptors, directory relocation by external processes, forced desktop shutdown with unsent editor text, and physical storage failures remain outside the established guarantees.

## Desktop qualification

The offscreen desktop recovery scenario uses the native plugins, a disposable synthetic course and the existing integration harness. It takes no screenshots.

    python -B tests/integration/workbench/recovery.py '<terminal-resources>:<qml>'

Immediate window closure flushes an edit when the backend responds. If the editor still has unsaved changes at the close timeout, the window reopens so the user can resolve them. A conflict or missing-document buffer can close after its current contents have been acknowledged in a recovery file.

Killing the window and backend before an autosave reaches disk can lose the pending buffer. The qualification reproduced this limit while preserving the previous file byte for byte. Closing during a structural operation can interrupt it. In the tested transfer, the destination had been published and the source remained intact. Reopening reported the locations of retained recovery data. Review current files alongside those copies before retrying.

In the restricted test environment, both Quickshell's IPC server and a plain Python Unix socket bind failed. With Unix socket access enabled, the existing IPC regression and all four desktop recovery scenarios passed.


## Production acceptance

Independent O.FINAL.b acceptance qualified Workbench commit `60391510198f82757f5b350f5b68370284652344` for normal intensive pedagogical production. It found no new P0 or production-blocking P1. The review used the final full profile (32/32 scenarios, 50 launches), desktop recovery results and preservation results. A fresh preservation suite passed 15/15 at the qualified revision. This superseded O.FINAL's hold on rollback ownership and recovery isolation. No new performance qualification was performed.

### Open preservation work

- **P2 — Recovery cleanup identity.** An external process that replaces the private `.qwb-recovery` directory during publication and reuses active snapshot basenames can lose its replacement files during cleanup. The moved original snapshots survive. Pause external restore or synchronization of that directory during editing. Cleanup should verify directory and file identity, retain uncertain entries and report the change.
- **P3 — Exact transfer assertions.** Add a deterministic fixture that asserts the exact source-to-destination digest and declaration mapping and checks unrelated paths. The project scenario compares complete digest maps across undo and redo but derives retained additions from the transfer. Keep the central collision and declaration checks.
- **P3 — Dormant retirement bookkeeping.** Review and remove unreachable resource retirement paths in `History.step` after confirming callers. Update the history and cross-filesystem move descriptions to match the retention contract.
