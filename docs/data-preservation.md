# Data preservation contract

The O.S audit inventories the UI paths. The filesystem owners are:

- Backend project.write publishes editor, structural and history writes through commit. Missing-document restore also calls write.
- project.create publishes copied transfer resources. import_files owns resource imports.
- History owns undo and redo. Resource creation history does not establish exclusive dependency ownership.
- Explorer files.py owns creation, rename, copy, move and trash. safety.py supplies guarded rename and source retirement. journal.py records detached operations.

Validate revisions and structure before mutation. Reject ambiguous targets and preserve pending text. Publish new destinations exclusively. Displaced unexpected revisions must remain recoverable and be reported. Keep resources when ownership or references are uncertain. Confine import publication to a verified directory without following destination links. Preserve recovery data across interruption and restart. Prefer duplication when retirement cannot be verified.

Cooperating writers can coordinate. External programs can ignore locks, mutate open inodes, rename directory trees and delete recovery files. Directory descriptors pin objects and do not prevent an external rename. Filesystem synchronization is subject to storage guarantees. Multi-file operations provide recovery, with independently visible publication of each file.

## Publication and recovery

- Document updates use a directory lock for cooperating writers. Linux atomic exchange captures the actual displaced file. If an external writer wins the race after validation, Workbench reports a conflict and leaves the displaced revision in the reported `.qwb-write-*.tmp` file. The proposed revision can already be visible at the document path. The editor also saves pending text in its state recovery directory when possible.
- Multi-document edits save synced before images in each document directory's `.qwb-recovery` folder before publishing. Reported failures reconcile attempted paths against their before and after images before rollback. Incomplete rollback leaves the snapshots available. A successful operation can remove its before images. Undo history remains session-local.
- After an interrupted operation, compare live documents, before images and any displaced files before retrying. Copy these files to fresh names before reconciling changes. Repeating inspection and copying to exclusive names does not modify any original or recovery file. There is no automatic replay or cross-file commit marker.
- Imports use exclusive publication relative to a pinned directory opened without following symlinks below the authorized root. Transfer copies are staged before publication. Undo keeps previously copied resources and their declarations because other documents or code may use them. Redo checks retained bytes.
- Explorer reports a cross-filesystem move as a completed copy with the original retained. Independent writers can replace either side between filesystem calls. Verify the copy before removing the source. Same-filesystem moves still use guarded rename.

These guarantees assume ordinary local Linux filesystem semantics. Build and qualification cover the targeted backend paths. Privileged writers, arbitrary changes through open file descriptors, directory relocation by external processes, forced desktop shutdown with unsent editor text, and physical storage failures remain outside the established guarantees.
