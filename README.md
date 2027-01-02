# Quarto Workbench

**A nonlinear editor for presentations.**

A source-first desktop editor for Quarto Reveal.js presentations, built with Quickshell for Arch Linux.

## Workspace

Workbench provides two complementary modes operating on the same QMD sources.

### Editor

- Structural navigation through slides, sections and blocks.
- Source editing with syntax highlighting, folding and contextual snippets.
- Synchronized slide preview.
- Resource browsing and integrated terminals.
- Contextual AI assistance with Claude and Codex.

### Overview

- Multi-presentation timeline with temporal planning.
- Visual contact sheet.
- Drag-and-drop editing of slides and blocks within and across presentations.
- Continuous zoom from course structure to individual slides.

The assistant operates at multiple scales: Selection, Slide, Block, Lecture, Project and Extensions.

Quarto documents remain the source of truth. No additional project manifest or proprietary document format is required. Computational cells are executed only when explicitly requested.

## Installation

Requires Arch Linux and [Quarto 2 (`q2`)](https://github.com/quarto-dev/q2/releases) on your PATH.

Download `quarto-workbench.tar.gz` from the [latest stable release](https://github.com/nsviel/quarto-workbench/releases/latest).

```sh
tar -xzf quarto-workbench.tar.gz
cd quarto-workbench
./install
quarto-workbench
```

The installer checks system dependencies and builds native plugins locally.

Open a project folder from the application or directly:

```sh
quarto-workbench /path/to/project
```

To update, run `./install` from the new archive. Use `./install --check` to verify the active installation.

## Development

Built with QML, Python and native C++ plugins.

- [Documentation](docs/quarto-workbench.md)
- [Data preservation](docs/data-preservation.md)
- [Repository organization](AGENTS.md)
- [Release process](docs/quarto-workbench.md#publishing-a-release)

Documentation on `main` describes current development. See release tags for version-specific documentation.

## License

[GPL-3.0](LICENSE).

The integrated terminal uses a patched version of [QMLTermWidget](https://github.com/Swordfish90/qmltermwidget), downloaded and built locally under its original license.
