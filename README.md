# Quarto Workbench

**A nonlinear editor for presentations.**

Quarto Workbench is an open-source desktop environment for designing, editing and organizing Quarto Reveal.js presentations.

Inspired by nonlinear video editing, it combines source-based authoring with visual composition, structural editing, temporal planning and contextual AI assistance.

From a single line of Markdown to an entire course, Workbench lets you work at the scale that matters.

Built with Quickshell for Arch Linux.

## Features

- **Source-first editing** — Quarto Markdown remains the source of truth.
- **Structural editing** — manipulate slides, sections and blocks independently of their source code.
- **Multi-presentation timeline** — organize entire courses, move content between presentations and plan teaching time.
- **Contact sheet** — explore presentations visually at a glance.
- **Live preview** — keep source, structure and rendered slides synchronized.
- **Resource management** — browse, preview and integrate local assets.
- **Contextual AI assistance** — work across selections, slides, blocks, presentations, projects and extensions with Claude and Codex.
- **Integrated development environment** — terminals, rendering diagnostics and Quarto extension workflows.

## Two complementary workspaces

### Editor

Write, compose and refine individual presentations.

The Editor brings together structural navigation, QMD source editing, slide preview, resources and AI assistance in a single workspace.

Syntax highlighting, code folding and contextual structure insertion reduce the friction of working with complex Quarto documents.

### Overview

Think beyond individual slides.

The Overview introduces a nonlinear approach to presentation design, inspired by video editing software.

**Timeline**

Each presentation occupies its own track. Slides and pedagogical blocks can be reorganized within and across presentations, while their durations provide a shared temporal representation of the project.

Zoom from the overall course structure to individual slide previews.

**Contact Sheet**

Explore presentations through a visual overview of their slides, organized by pedagogical blocks.

Both workspaces operate directly on the same Quarto sources.

## AI assistance at every scale

Workbench integrates Claude and Codex into the authoring environment.

Choose the context appropriate to your task:

| Context | Scope |
|---|---|
| Selection | Selected source content |
| Slide | Current slide |
| Block | Pedagogical block |
| Lecture | Entire presentation |
| Project | Quarto project |
| Extensions | Local Quarto extensions |

The assistant is designed to support the authoring process while preserving human control over the source documents.

## Philosophy

Quarto provides a powerful, programmable and reproducible foundation for presentations. Workbench builds on this foundation rather than replacing it.

Its design follows five principles:

- **Source first** — documents remain the source of truth.
- **Visual composition** — manipulate content beyond individual lines of code.
- **Multiple scales** — move seamlessly between details and overall structure.
- **Integrated workflows** — editing, rendering, resources and assistance coexist.
- **Human control** — technology supports the author rather than replacing them.

Workbench is not another presentation format. It is a different way of working with Quarto.

## Installation

Workbench currently targets Arch Linux.

Install [Quarto 2 (`q2`)](https://github.com/quarto-dev/q2/releases) and make it available on your PATH.

Download `quarto-workbench.tar.gz` from the [latest stable release](https://github.com/nsviel/quarto-workbench/releases/latest).

```sh
tar -xzf quarto-workbench.tar.gz
cd quarto-workbench
./install
quarto-workbench
```

The installer lists missing system dependencies and compiles the native plugins locally. The first build may download pinned dependencies from GitHub.

To open an existing project directly:

```sh
quarto-workbench /path/to/project
```

To update, run `./install` from the new release archive.

To verify the active installation:

```sh
./install --check
```

See the [installation guide](docs/quarto-workbench.md#installation) for additional information and recovery procedures.

## Working with Quarto projects

Open a folder containing one or several Quarto Reveal.js presentations.

Workbench discovers presentations automatically, whether they belong to independent Quarto projects or share a common compilation context.

No proprietary document format or project manifest is required.

Computational code cells are executed only when explicitly requested.

## Development

Workbench is built with QML, Python and native plugins, using Quickshell as its desktop foundation.

- [Documentation](docs/quarto-workbench.md)
- [Data preservation](docs/data-preservation.md)
- [Repository organization](AGENTS.md)
- [Release process](docs/quarto-workbench.md#publishing-a-release)

The documentation on `main` describes current development. Consult the corresponding release tag for version-specific documentation.

## License

Quarto Workbench is distributed under the [GPL-3.0 license](LICENSE).

The integrated terminal uses a patched version of [QMLTermWidget](https://github.com/Swordfish90/qmltermwidget), downloaded and built locally. Its sources retain their original authorship and license.

Workbench originated as part of a personal desktop environment before becoming an independent open-source project.
