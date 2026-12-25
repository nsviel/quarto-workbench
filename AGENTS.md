# Instructions for agents

- Proportionate validation: the most targeted test while working, the others once
  at the end if the diff touches what they cover. Commands:
  [docs/quarto-workbench.md](docs/quarto-workbench.md#validation), which says
  what each category of change needs.
- Assert, do not look: geometry, visibility, selection, styling, model and saved
  state are checked in the scenario. Screenshots only to qualify something visual,
  to diagnose a failure, or for what no assertion can establish; they are not
  taken on a successful run, and those a failure leaves are read one at a time and
  only when its text does not explain it. Report measurements, assertions and
  failures as short text, not as dumps.
- Wait on a condition, a process handle or the harness's completion signal. No
  `pgrep` on a command line, which matches the shell that waits.
- A window without the native plugins is a degraded mode: it qualifies nothing.
- Offscreen tests, temporary `HOME` and XDG directories, synthetic courses or
  copies. Never the original courses.
- The operator installs (`./install`) and runs the trials in a graphical session.
- Code copied from the dotfiles (see README): no shared library.
- Commit when asked or when a piece of work is closed; no remote publication
  without an explicit request.

## Where things are

| Looking for | Start at |
|---|---|
| Window, panes, shared state, shortcuts | `src/workbench/WorkbenchWindow.qml` |
| Splitters, columns, pane headers, mode switch | `src/workbench/layout/` |
| Dock of assistants and terminals, assistant applied to the deck | `src/workbench/dock/` |
| Diagnostics list and render log | `src/workbench/diagnostics/` |
| Resources and slide preview, review and prompt dialogs | `src/workbench/*.qml` |
| Editing, highlighting, folding, snippets | `src/workbench/editor/` |
| Slide tree, Timeline, Contact Sheet, presentation visibility | `src/workbench/structure/` |
| What content needs in another presentation: resources, context | `src/workbench/backend/resources.py` |
| QMD analysis, structural operations, rendering | `src/workbench/backend/` (`Backend.qml` talks to `backend.py`) |
| Assistant request, isolation and protocol | `src/assistant/` (`AIService.qml`, `assistant_*.py`) |
| Claude and Codex: adapters, sign-in, network proxy | `src/assistant/providers/` |
| Reading PDF and spreadsheet attachments | `src/assistant/documents/` |
| Conversation panel and its dialogs | `src/assistant/ui/` |
| Listing, navigation, sessions and preferences of files | `src/files/browsing/` |
| Copy, move, trash, journal and safety of files | `src/files/operations/` |
| Explorer, folder picker, viewer, contextual actions | `src/files/ui/` |
| Terminal sessions | `src/terminal/` |
| XDG paths | `src/platform/` |
| Theme (`Config.qml`) and generic components | `src/ui/` (`controls/`, `navigation/`, `feedback/`, `layout/`) |

## Organization

- A directory belongs to one responsibility. Interface specific to a domain stays
  in it; `src/ui` holds only components that know nothing of courses, decks,
  assistants or files.
- `src/ui`, `src/files` and `src/assistant` have a `qmldir` at their root: it is
  their only import path (`import "../ui"`), never a subfolder. A new component
  is declared there. A file inside one of them that names a type of its domain
  imports `".."`, even for a neighbour: Quickshell does not give these subfolders
  the implicit import of their own types.
- `src/workbench` imports its subfolders one by one; it has no `qmldir`.
- Python scripts import each other by name. `assistant_request.py` adds
  `providers/` and `documents/` to the path; `document_sheet.py` binds the modules
  of its sandbox flat into `/work`, so what it needs must be listed there.
- A subfolder is made when a domain has several files for more than one purpose.
  No folder for a single file; `terminal` and `platform` stay flat.
