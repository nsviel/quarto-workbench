# Quarto Workbench

A Quickshell desktop editor for Quarto Reveal.js presentations on Arch Linux. Open a project folder to navigate slides, edit `.qmd` source, and preview rendered presentations.

Download `quarto-workbench.tar.gz` from the [latest stable release](https://github.com/nsviel/quarto-workbench/releases/latest). Install [Quarto 2 (`q2`)](https://github.com/quarto-dev/q2/releases) separately and make it available on your PATH. The installer lists missing Arch packages and compiles native plugins locally. The first native build downloads pinned sources from GitHub if they are absent from the local cache.

```sh
tar -xzf quarto-workbench.tar.gz
cd quarto-workbench
./install
quarto-workbench
```

Choose **Open folder** on first launch, or pass a project directory to `quarto-workbench`. Run `./install --check` from the extracted archive to verify the active release, launchers and native plugins. To update, run `./install` from the new archive. Installation logs are in `${XDG_CACHE_HOME:-$HOME/.cache}/quarto-workbench/`. See the [installation guide](docs/quarto-workbench.md#installation) for the installed layout and recovery.

See the [v0.1.0 documentation](https://github.com/nsviel/quarto-workbench/blob/v0.1.0/docs/quarto-workbench.md) for the current stable release. The [documentation on `main`](docs/quarto-workbench.md) covers current development.

## Philosophy

Quarto provides a powerful, programmable and reproducible foundation for presentations. However, working directly with large source documents can make structural editing and long-term maintenance cumbersome.

Quarto Workbench aims to bridge the gap between source-based authoring and visual presentation editors, without sacrificing the flexibility of code.

Its design follows five principles:

- **Source first** — Quarto documents remain the source of truth.
- **Structural editing** — navigate and manipulate presentations beyond individual lines of code.
- **Human control** — AI assists the author rather than replacing the authoring process.
- **Integrated workflows** — editing, rendering, resources, terminals and AI assistance coexist in the same environment.
- **Multiple scales** — work from individual slide elements to the organization of entire courses.

## Workspace on `main`

The current development branch includes the Overview with Timeline and Contact Sheet. These additions are newer than the v0.1.0 release.

Workbench provides two complementary modes.

### Editor

A workspace dedicated to writing and composing presentations:

- Structural navigation through slides and sections.
- QMD source editing with syntax highlighting.
- Slide preview and rendering.
- Resource exploration.
- Integrated terminals.
- Contextual AI assistance.
- Rendering logs and application diagnostics.

### Overview

A workspace dedicated to higher-level presentation organization.

The selected slide stays in a large preview, and the chosen presentations of a project are laid out under it in one of two modes: a timeline, one track per presentation with its blocks as coloured segments and every slide at its place in the source; and a contact sheet of every slide, block by block. Each block carries a pedagogical description kept in the QMD source. Presentations created, renamed or removed appear at once, and a double click on a slide opens it in the editor.

Compact counts of slides, hidden slides and quizzes show the size of the project, of each presentation and of its blocks and sections. The [workflow and its limits](docs/quarto-workbench.md#overview) are documented.

Both modes operate on the same Quarto sources.

The opened folder is a project holding one or several presentations, each a
`.qmd` rendering as Reveal.js slides: independent Quarto projects side by side,
or many sources under one `_quarto.yml`. No manifest is added. Each presentation
keeps its own rendering and place in the source. Code cells run only when asked, with
[Render with execution](docs/quarto-workbench.md#code-execution).

## Architecture

Workbench is built around a QML interface, a Python backend and native plugins.

```text
install, bin/                      Installation and launch
distribution/                      Arch dependencies, desktop entry and release scripts
shell.qml                          Quickshell entry point
src/workbench/                     The window and its Resources and preview panes
  layout/ dock/ diagnostics/       Columns and headers, assistant and terminal dock, diagnostics
  editor/ structure/ backend/      QMD editor, structure tree and Overview, Python backend
src/assistant/                     Assistant service and request
  providers/ documents/ ui/        Claude and Codex, document reading, conversation panel
src/files/                         File management
  browsing/ operations/ ui/        Listing and navigation, file operations, explorer and viewer
src/terminal/                      Terminal sessions
src/platform/                      XDG paths, QML and Python
src/ui/                            Theme and generic components
plugins/                           Native plugins
tests/                             Test suites
docs/                              Documentation
```

Native plugins provide QMD syntax highlighting and an integrated terminal based on a patched version of QMLTermWidget.

[AGENTS.md](AGENTS.md#where-things-are) tells where each responsibility lives.

## Development

- [Documentation and testing](docs/quarto-workbench.md)
- [Release process](docs/quarto-workbench.md#publishing-a-release)

## Project history

Quarto Workbench originated as part of a personal desktop environment and was extracted into an independent project at commit `e6c39fd4697700b12873be4e49c59e231c4d5ba8` of the original dotfiles repository.

`src/assistant`, `src/files`, `src/terminal`, `src/platform`, most of `src/ui` and `plugins/terminal` began as independent copies of components of that repository (then under `src/core` and `src/modules`). They do not depend on a shared library or synchronization mechanism with the original project.

Parts of those copies that only served the original desktop (calendar import, note search, remote machines, system updates, Proton Drive and archive browsing) have since been removed; they remain in the history of this repository.

## License

Quarto Workbench, including components inherited from the original dotfiles, is distributed under the [GPL-3.0 license](LICENSE).

The installer retrieves [QMLTermWidget](https://github.com/Swordfish90/qmltermwidget) at a pinned revision, applies `plugins/terminal/linear-text-blending.patch` and builds it locally.

QMLTermWidget sources are not included in this repository or its release archive and retain their original authorship and license.
