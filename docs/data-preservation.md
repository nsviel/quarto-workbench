# Data preservation contract

The O.S audit inventories the UI paths. The filesystem owners are:

- Backend project.write publishes editor, structural and history writes through commit. Missing-document restore also calls write.
- project.create publishes copied transfer resources. import_files owns resource imports.
- History owns undo and redo. Resource creation history does not establish exclusive dependency ownership.
- Explorer files.py owns creation, rename, copy, move and trash. safety.py supplies guarded rename and source retirement. journal.py records detached operations.

Validate revisions and structure before mutation. Reject ambiguous targets and preserve pending text. Publish new destinations exclusively. Displaced unexpected revisions must remain recoverable and be reported. Keep resources when ownership or references are uncertain. Confine import publication to a verified directory without following destination links. Preserve recovery data across interruption and restart. Prefer duplication when retirement cannot be verified.

Cooperating writers can coordinate. External programs can ignore locks, mutate open inodes, rename directory trees and delete recovery files. Directory descriptors pin objects and do not prevent an external rename. Filesystem synchronization is subject to storage guarantees. Multi-file operations provide recovery, with independently visible publication of each file.
