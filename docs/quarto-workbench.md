# Quarto Workbench

A Quickshell application for the structural editing of Quarto/Reveal.js
presentations. The `.qmd` file remains the only source of truth: it can also be
edited in Zed, and it compiles without the application.

## Starting

From the Teaching button of the dotfiles (once connected), from the application
launcher, or:

```sh
quarto-workbench               # resumes the last working folder
quarto-workbench <folder>      # opens this folder
```

The window does not reload its configuration on the fly: a change to the
repository takes effect at the next opening, without rebuilding an editor, its
conversations and its terminals under your fingers.

No folder is preselected. At the first launch, **Open folder** (or `Ctrl+O`, or
the folder button on the left of the toolbar) chooses the working folder; it is
reopened the next times. A folder holding more than 200 `.qmd` files is refused.

The picker is the Files explorer (copied from the dotfiles) shown over the
window, opened on the current working folder (else the home folder). **Open**
validates the folder shown, not the selected row; **Cancel** or `Esc` closes
without changing anything. The window shortcuts are suspended while it is shown.

The window is an ordinary window, separate from the bar: it tiles, resizes and
maximises. A single instance is open.

## Projects and presentations

| Term | What it is | What it decides |
|---|---|---|
| **Project** | the opened folder | what is listed, the wider resources, the undo history |
| **Presentation** | one `.qmd` that renders on its own as Reveal.js slides | identity, selection, render |
| **Quarto context** | the folder of the nearest `_quarto.yml`, else that of the document | what is mirrored and rendered, inherited settings, extensions, declared resources |
| **Document folder** | where the `.qmd` lies | relative paths, `content/`, new terminals |
| Section, slide | structure inside a presentation | |

The context is compilation infrastructure, not identity: several presentations
may share one. Both layouts work, with no manifest or imposed folder names:
independent Quarto projects side by side, or one `_quarto.yml` above many
sources (`src/CM1/fr.qmd`, `src/CM1/en.qmd`, `src/CM2/fr.qmd`…). Language
variants are separate presentations; nothing groups them.

**What is a presentation.** The first format declared decides, as for `q2`:
`revealjs`, or a custom `*-revealjs`. It is read in the front matter, else in the
`_metadata.yml` of the folders up to the context, else in `_quarto.yml`, else in
the extension that defines the project type. Not listed:

- names starting with `_` or `.`, files or folders;
- what `project.render` leaves out (`q2` refuses to render it);
- a document without a format of its own that another one includes
  (`{{< include >}}`, at any depth): a fragment;
- a document without a format of its own named `README` or `CHANGELOG`, or in a
  `doc` or `docs` folder of its context: documentation;
- documents of another format, or of none.

### Live changes

The list follows the files while the folder is open: documents created, renamed,
moved or removed, and changes of front matter, `_quarto.yml` or `_metadata.yml`.
The folders are watched with inotify and the project is listed again only after
such an event, 0.3 s after the last of a burst (2 s at most).

- A renamed or moved presentation keeps what belongs to it: selected slide,
  folds, scroll, thumbnails, undo steps. A move that could not
  be observed, into a folder created an instant before, is recognised by the
  text being exactly the same.
- When the active one is removed and everything typed is saved, the next
  presentation of the list takes its place, and a message says so.
- When it is removed **with unsaved typing**, it stays shown. A banner gives the
  recovery copy, which follows what is typed, and offers **Write the file
  again**, **Copy my text** and **Close without it**. Nothing is written meanwhile
  and the presentation cannot be left. A file that comes back takes the typing.
- The open document stays listed while its file exists, even when it stops being
  a presentation (its front matter half typed, or changed to another format). It
  leaves the list once another one is chosen.

**Names.** A presentation is called by its `title`, else its `pagetitle`, and its
path in the project is shown with it, so that `CM1/fr.qmd` and `CM2/fr.qmd` stay
apart. Messages use a short name taken from the path (`CM1 · fr`).

The active presentation is the active document, in both modes. As soon as there
are several, a selector next to the project names it and switches to another. In
Editor mode, **Structure** shows it alone; in [Overview](#overview), the
displayed presentations are laid out, and choosing anything of another one
switches to it.

**What the bar calls them.** The project is named by `project.title` of its
`_quarto.yml` (else a `title` at its top, else the title its presentations'
contexts share, else the folder, by its last two levels). A presentation is
called by its `pagetitle` (else its title) without the project's name:
`CM1 - Big Data` reads `Big Data / CM1`. Two that would read alike take the name
made of their path. Source paths are in tooltips.

| Specific to each presentation | Specific to each context | Common to the window |
|---|---|---|
| last slide, render state and its log, errors of its render, scroll of its tree | extensions, inherited settings, suggested classes and shortcodes, render mirror | undo history, assistant and terminal tabs, **Errors** tab, layout |

Switching presentation first saves the typing in progress; nothing changes while
the save fails or a conflict is not settled. A terminal already open keeps its
folder; a new one starts in that of the active document. Since **Ctrl+Z** can
reach a presentation that is no longer shown, a message says so, as when a
proposal of the assistant is applied elsewhere than on screen.

## Layout

Editor uses three columns, which first take 20, 52 and 28 % of the window:

| Column | Content |
|---|---|
| left, navigation | **Structure** |
| centre, work | **Slide**, with the editor underneath |
| right, tools | **Resources**, under it the dock (assistant, terminal) |

The two side columns are resized by their splitter and each folds with its
toolbar button (**Structure**, **Tools**); the centre takes the room, with
minimum widths in a small window. In the centre and right columns, the horizontal
splitter moves and a pane can fold or take its whole column. Restoring it gives
back the previous layout. Sessions, conversations, processes and scroll
positions remain.

In Overview, Timeline and Contact Sheet span the workspace below Slide and
Assistant. The horizontal splitter sets the height of the upper row. The
vertical splitter within that row sets the width of Assistant, and the
**Assistant** toolbar button hides or shows it. Editor and Overview remember
their sizes and visibility independently. Assistant sessions are shared across
both modes.

- **Structure**: the active presentation's cover, sections, blocks and slides,
  with thumbnails, single or multiple selection and structural operations.
  The header button folds or unfolds the cover, sections and blocks. Each
  presentation keeps its scroll position and fold state. **Edit entire
  presentation**, immediately to the left of the folding button and in the
  context menu, opens the full QMD source.
- **Editor**: the QMD source of the selection only, with the line numbers of the
  file. Its header carries undo, redo, render again, [render with execution](#code-execution), search, maximise and fold.
- **Slide**: the image in the native format of the slide, in the largest possible
  frame, and its bar, centred in the height of the pane.

On the left of the toolbar, the button of the open folder shows the project name,
with its path as a tooltip; then `/` and the
[presentation](#projects-and-presentations) selector with its short name, if
there are several, else the title of the only one. In the middle of the window,
whatever the width of the two sides, the switch between the two modes, the active
one on a coloured background:

- **Editor** shows the editor and the slide.
- **Overview** (`Ctrl+Shift+O`) keeps the slide and lays the project out under
  it: see [below](#overview).

The presentation selector and Timeline track headers return to each
presentation's own selection and Slide preview, including on restart. A block
selection keeps its preview target separate. If the remembered slide was deleted,
Workbench uses the closest remaining source position.

Both keep the same selection. In a narrow window, the names are shortened. On the
right, the icons with tooltips:

- In Editor, **Structure** and **Tools** toggle the left and right columns.
- In Overview, **Assistant** toggles the space to the right of Slide.

Then, after a separator:

- **Present** opens the current presentation at its first slide, in a Chromium
  window (see [Presenting](#presenting)).

Scroll over the slide image in Editor or Overview. Each wheel detent or touchpad
gesture moves one step. Scroll down to reveal the next fragment or open the next
rendered page, including quiz pages. Scroll up to reverse that sequence.
The Timeline follows the same sequence when every displayed track fits and no
horizontal scrollbar is needed. With overflowing tracks, the wheel scrolls the
Timeline.

Workbench applies each full Qt wheel notch (120 angle units) to the current
selection immediately. Smaller angle packets accumulate in the same direction.
Changing the selection or presentation clears partial input, and reversing
direction discards the old partial travel. Touchpad momentum leaves the current
page in place.

For a physical mouse check, close Workbench and launch it with
`QWB_WHEEL_TRACE=1 quarto-workbench 2>&1 | grep --line-buffered qwb-wheel`.
Over the slide image or a fitted Timeline, turn individual detents with a pause
between them, then turn several quickly and alternate directions. Each trace
line gives the Qt device, phase, both angle and pixel axes, and the number of
navigation steps and the remainder. A packet without a scroll phase uses its
angles when present, including when Qt reports the device as a touchpad.
Phased touchpad gestures prefer pixels. With a high-resolution wheel, individual physical detents may
total slightly more or less than 120 units. The remainder carries forward to
the next packet in the same direction.

A click on the Slide header folds the preview. In Overview, Assistant can stay
open beside the folded preview. In Editor, until their splitters have been
moved, the slide takes the width
of the centre (at most half of the height) and the dock 60 % of the right column;
afterwards the chosen shares are kept. In Editor, a thin horizontal splitter
separates the preview from the QMD source. Right-click the splitter to fold or
unfold the source. Use `Shift+F10` in the source to open the menu for maximising
the editor, restoring the split, renaming the selection or folding code. Use `Ctrl+F` for find and replace, `Ctrl+Z` to undo, and
`Ctrl+Shift+Z` to redo.

### Overview

Two areas, one over the other, without a left column:

- **Slide**, the same pane as in Editor, shows the selected slide in its native
  format, with the presentation name in its header. The previous and next slide,
  the page number, the fragments and **live** are under the preview. It folds by
  its header and takes the whole column with its maximise button.
- **Overview**, under it, in one of two modes. The splitter between them is
  remembered, apart from that of Editor, as are the folding and maximising of
  Slide here.

The switch at the left of its header chooses the mode, remembered for each
project. Both are views of one structural model: selection, menu, keys, drag and
drop, undo and transfers between presentations are the same in both and in
Structure. Selecting a block opens its source and keeps the slide already in
the preview, even across presentations. Selecting a slide updates the preview.
A double click on a slide, or `Enter`, opens it in Editor.

| Mode | Shows |
|---|---|
| **Timeline** (default) | one horizontal track per presentation on a shared elapsed-time ruler |
| **Contact Sheet** | one column per presentation: every slide, block by block |

#### Timeline

- All tracks share a ruler in elapsed planned minutes and seconds and scroll
  together. The displayed tracks share the available height below the ruler.
  Deep block stacks and stacked hidden-slide markers can require vertical
  scrolling. Pictures fit their cells in their native proportions.
- The header of a track stays in place: it gives the presentation, its slides,
  hidden slides and quizzes, marks the active one with an accented bar, and stands
  for the document (select it, its menu, drop on it to append).
- Each block has a coloured header above its slides, which sit on neutral dark surfaces. Its width represents
  its allocated duration. It
  shows the title, slide count and, where there is room, its description.
  Slides outside blocks appear on the same ruler. An explicitly timed block keeps its budget
  even when empty.
- The horizontal **Zoom** ranges from 3 to 240 pixels per planned minute.
  The graduation adapts to the scale. `Ctrl`+wheel zooms around the pointer.
  The slider zooms around the visible selection or the middle of the viewport.
  The fit button starts at the beginning and fits the longest presentation
  within the zoom range. Cells under 48 pixels wide use muted block colors.
  At 48 pixels and above they show pictures after interactive zoom settles.
- A section is told by its title slide, marked at its left, which selects and
  moves the whole of it.
- The wheel scrolls the tracks; with `Shift`, or when they all fit, it goes along
  them. `←` `→` go from one slide to the next, `↑` `↓` to the slide at the same
  place on the neighbouring track, `F2` asks for the name.
- A click on the button at the end of a segment, or a double click on the segment,
  edits its [description](#block-titles-and-descriptions).

#### Planned duration

Set a presentation target with the top-level `duration` key in the QMD front
matter, for example `duration: 50min`. Set a block budget in the metadata
comments immediately after its opening marker, beside its title and description.

```markdown
<!-- BLOC -->
<!-- title: Application pratique -->
<!-- duration: 20min -->

## Travail en groupe

## Correction collective

<!-- /BLOC -->
```

A visible source slide counts as one minute by default, both inside blocks
without an explicit budget and outside blocks. A quiz counts as one slide.
Hidden slides stay on the track as individual markers and do not advance the
ruler. Durations accept seconds (`90s`), minutes (`20min`), hours (`1h`), or a
clock value (`1:30`). A number alone is in minutes.

An explicit block budget replaces its default duration. Nested blocks keep
their own budgets, extending the enclosing block when theirs exceed its
budget. The remaining width is shared by the visible slides directly in the
block. The track header shows the total, the presentation target and the
remaining time or overrun. Invalid or repeated block durations appear in the
track header tooltip. Existing slide duration comments stay in the QMD and
have no effect on the plan.

Drag anywhere along a block’s right divider to adjust its duration in whole seconds.
The tooltip shows the draft. Release to write the comment or press Escape to
cancel. Double-click the displayed duration or choose **Edit planned
duration…** for precise input. **Reset duration** removes the block comment and
restores the default of one minute per visible slide. Undo and redo use the existing history.
Implicit block durations are calculated without editing the QMD.

#### Contact Sheet

- A column holds as many slides abreast as its width allows, in their shape,
  without titles. A slide opening a section stands for that section.
- Each [block](#blocks) starts its own grid, under a header with its title, slide
  count and description on one line, marked by its colour; the slides after it
  that are in no block start another. The header selects, renames and moves the
  block, and takes a drop before, inside or after it.
- `▶` (a double click, or `←` `→`) closes and opens a block, the button of the
  header all of them, for as long as the window. Nothing acts on a selection that
  a closed block hides before showing it, and a range that only passes into an
  open block does not take the whole of it.
- The button at the right of a block header, or a double click on its
  description, edits it.
- `←` `→` go from one slide to the next, `↑` `↓` a line at a time.
- Columns scroll on their own; when they do not all fit (at least 280 px each),
  the horizontal bar, the horizontal wheel or `Shift`+wheel move across them.

#### Presentations shown

**Presentations**, at the right of the header, lists every presentation with
its visibility in Overview, plus **All** and **None**. Click anywhere on a row
to change its visibility. The active presentation keeps its selection when
left out. Visibility is remembered per project. New presentations are shown.

#### Block titles and descriptions

A description, as a title, is metadata of its [block](#blocks), read and written
right after the opening marker. It moves, copies, hides, transfers and undoes
with the block; **Remove block markers** removes both with them. `<!--` and `-->`
typed in one are written `<!~~` and `~~>`. The assistant receives the
descriptions of the blocks around what it is asked about.

#### Indicators

Presentation indicators count the pages returned by Reveal.js for the current
render. The project and displayed totals list rendered pages and source-only
slides separately. A slide is hidden in the source when it is commented out or
has `visibility="hidden"`. Hidden slides are counted separately.

Structure, Timeline and Contact Sheet label each slide with its rendered page
number. A quiz occupies one structural row or cell and shows a range, such as
`19–21`. A block counts the rendered pages mapped to its slides and lists any
source-only slides separately. Timeline's ruler indicates elapsed planned time.
When the current source has no valid
render, its numbered rows are marked `Source` and its counters say
`source slides`. Pages produced by includes or filters contribute to the deck
total even when they have no corresponding structural row.

#### Workflow

1. Open the folder: its presentations are found and listed, and the list follows
   files created, renamed and removed.
2. `Ctrl+Shift+O`, choose under **Presentations** what to compare, read the plan
   on the **Timeline** zoomed out, the slides zoomed in or in the **Contact
   Sheet**.
3. Select and reorganise in either mode, within a presentation or across; a
   transfer takes its resources. `Ctrl+Z` undoes it as one step.
4. Double click a slide, or `Enter`, to write it; `Ctrl+Shift+O` comes back to
   Overview as it was left.

What Overview does not do is listed under [Limits](#limits).

Selection is kept when switching between modes, which render nothing again; each
opens at the selection. When columns appear or go, each keeps its scroll and the
one at the left edge stays there.

### Surfaces

Workbench takes its interface theme from the local Organide sources at
`16d3c8a`. Its tokens live in `src/ui/Config.qml`, which feeds the palette
of Qt Quick Controls and custom components.

| Area | Organide reference | Workbench application |
|---|---|---|
| Typography and icons | `ui/Config.qml` and `ui/controls/PopupActionButton.qml` separate Adwaita Sans, Nerd Font glyphs and JetBrains Mono | Adwaita Sans replaces the interface monospace. Source, terminals, logs and selected numeric readouts use the monospace family |
| Surface hierarchy and headers | `app/Organide.qml` sets the Qt palette and uses the base surface for the top bar. `ui/Config.qml` defines work, structure, conversation, viewport and header surfaces | The top bar uses `#191919`. Structure and the tools column share `#0C0C0C`. The preview and Contact Sheet share `#141516`. The QMD source and Timeline use `#101112`. Pane titles sit on their column surfaces |
| Metrics and corners | `ui/Config.qml` uses spacing of 4 and 8 px, square controls and 4 px secondary tabs. Organide project tabs have their own larger radius | Shared control metrics follow these conventions. Workbench keeps its compact labels, row heights and existing pane geometry |
| Hover, selection and focus | `RowBackground.qml` uses translucent tree highlights. Secondary tabs use `#36464e`. `ActionMenuItem.qml` and `PopupActionButton.qml` use a blue focus outline | Tree rows retain the translucent hover. Selection uses `#304650`. Buttons, tabs and contextual menus share the hover and focus tokens |
| Popups and separators | `ActionMenu.qml` uses the raised surface and a one-pixel border. `PaneDivider.qml` uses muted hover and pressed fills in a 6 px handle | Popups use shared surfaces and borders. Panel rules are `#262626`, with a 5 px Workbench resize handle and Organide's pointer feedback |
| Scrollbars | `Organide.qml` supplies the palette to Qt Quick Controls and views retain their native scrollbars | Workbench sets the palette roles for scrollbar thumbs and retains each viewport's existing scrollbar policy |

Slide images retain their rendered content and the Timeline keeps its
pedagogical block colours.

### Statuses

The bar under the slide gathers:

- on the left, the render state: **Up to date**, **Rendering**, **Outdated**
  (typing not yet saved, or nothing compiled) or **Error**. The tooltip adds "code
  cells not run" (warnings are counted on the tab); a click opens the Render log.
  In a narrow column, only the coloured dot remains;
- in the centre, `X / N` and the previous or next slide of the document. The
  selector walks through the rendered pages of a quiz before moving to its
  neighbour. Without a current render, it shows `Source X / N`;
- on the right, **Render again**, **Render with execution**, the fragments and **live**.

While the mouse is over Slide, the **←** and **→** arrows act like the buttons
next to `X / N`, and **↑** and **↓** (`Shift`: extend) move the selection in
Structure. The pane then takes the keyboard, and gives it back when the mouse
leaves to whatever had it (editor, tree, terminal).

There is no global status bar. Passing information (reload, import,
presentation) replaces the document name in the window header for a few seconds;
failures appear in the **Errors** tab of [Diagnostics](#diagnostics). **Saved**
appears at the lower right of the QMD source. Session state appears in the tabs.
The **Diagnostics** button remains available when Slide or Tools is folded.

### Resources

On the left, the tree of the `content/` folder beside the document (else that of
its context, else the document folder), in compact rows with the icons of
**Files**. The header shows Resources and the active presentation. The list
follows changes in the watched folders;
on the right, the preview of the designated resource. Their splitter is
remembered. A click designates (`Ctrl`+click for several), the arrows move and
fold, `Enter` or a double click opens the file externally. While the mouse is
over Resources, these keys act on the pane and `Delete` moves the selection to the
trash; on leaving, the keyboard goes back to whatever had it.

The preview (`src/files/ui/FileViewer.qml`) keeps the ratio and shows dimensions,
format and size. It displays images (animated GIF and WebP, SVG), the first page
of a PDF and the first 200 lines of a text file of 256 KiB at most; videos,
sounds and other files only have their icon. Under an image, a checkerboard of
two theme greys, limited to its footprint, shows its transparent areas; the file
is not modified. A PDF page stays white.

From the tree as from the preview, dragging a file onto the editor inserts the
QMD code (image, video, audio or link) with a path relative to the document; an
image receives `{width=100%}`, without which some (SVG with no size) do not show
on the slide. Files dragged from another application onto the pane are copied into
the hovered folder (the one holding the hovered file), else into `content/image`;
the pane is then framed, the target folder highlighted, and the imported files
unfolded and selected. Folders themselves are not imported.

Right-click the header or empty space and choose **Open in File Manager** for
the resource folder. The menu on a directory can open that directory. The menu
on a file offers **Insert in the editor**, **Open**, and the actions of Files: terminal, copy of the path or of the file, **Rename**
and **Trash**. Renaming or trashing does not rewrite the references of the
documents.

### Dock

The dock shows conversation tabs in both modes and terminal tabs in Editor.
In Overview, `+` creates a conversation. In Editor, `+` creates an
assistant or a terminal (your shell, `$SHELL`, in the folder of the document; else the
login shell of the account, else `/bin/sh`); `×` or a middle click
closes a session, and a terminal is renamed in its tab. The dock is resized by its
splitter, can take the whole right column and folds down to its header. Changing tab, folding or maximising closes nothing: conversations, unsent
text and processes go on.

### Diagnostics

Click **Diagnostics** in the top bar in Editor or Overview. The dropdown is
anchored under the button and leaves both columns in place. It has two tabs:

- **Render log** shows the output of the last render. Clicking the render state
  under Slide opens this tab directly.
- **Errors** lists application errors and warnings, newest first. Repetitions
  are counted on their line. A successful render clears the render problems for
  its document. **Clear the errors** empties the list.

Both tabs scroll and allow text selection. **Copy diagnostics** copies the
active tab. Close the dropdown with its button, with **Esc**, or by clicking
outside. The top bar shows a red dot for errors, a blue dot while rendering
without recorded errors, an amber dot for warnings otherwise, and no dot
when all is clear. New diagnostics update the indicator without opening the
dropdown or taking focus.

### What is remembered

In `$XDG_STATE_HOME/quarto-workbench/quickshell/workbench/`: working folder,
document and selection, for each presentation the slide left, open branches, Editor or Overview, widths and folding of the side
columns, shares, folding and maximising of the panes in each mode, scale of the
Timeline, mode of Overview and presentations left out of it for each project,
share of the resource tree,
type of the active dock tab and the selected diagnostics tab.

Conversations and processes do not survive the closing of the window. On
reopening, an active tab of terminal type starts a shell again, and an assistant
tab opens on an empty conversation.

## Shortcuts

| Area | Keys | Action |
|---|---|---|
| Structure | `↑` `↓` (`Shift`) | Move through, extend the selection |
| Structure | `←` `→` | Fold, unfold; on a slide, previous or next as in Slide |
| Structure | `Enter` | Go to the editor |
| Structure | `Alt+↑` `Alt+↓` | Move the selection |
| Structure | `Ctrl+N`, `Ctrl+D`, `Delete` | New slide, duplicate, delete |
| Structure | `Ctrl+X`, `Ctrl+C`, `Ctrl+V` | [Cut, copy, paste](#structural-editing) |
| Structure | `Ctrl+A`, `Esc` | Select all, keep one (or give up a cut or a drag) |
| Structure | `Ctrl+G`, `F2` | Group into a block, rename (block or [slide title](#slide-titles)) |
| Structure | drag (`Ctrl`: copy) | Reorder, including into another presentation |
| Editor | `Ctrl+F` | Find and replace |
| Editor | `Ctrl+Space` | Completion |
| Editor | `Alt+Shift+→`, `Alt+Shift+←` | Expand, shrink the selection |
| Editor | `Ctrl+D` | Duplicate the selection (else the line) |
| Editor | `Ctrl+S`, `Esc` | Save at once, return to the tree |
| Everywhere (outside text fields and terminals) | `Ctrl+Z`, `Ctrl+Shift+Z` or `Ctrl+Y` | Undo, redo |
| Everywhere | `F5` | Recompile, without running code cells |
| Everywhere | `Ctrl+J` or ``Ctrl+` `` | Fold or unfold the dock in Editor, or toggle Assistant in Overview |
| Everywhere | `Ctrl+O` | Choose the working folder |

## Structures in the margin

Between the line numbers and the code, thin desaturated brackets draw the
structures shown in full, nested by depth: teaching block, section, slide, div,
code block, multi-line comment, front matter. The unit the pane shows in full has
no bracket: on a slide, no slide bracket; on a block, no block bracket, but those
of its slides. Paragraphs only appear under the pointer.

| Gesture in the margin | Effect |
|---|---|
| Hovering a bracket | lines tinted |
| Hovering right of the brackets | paragraph, else the innermost structure |
| Click on the bracket | selects the whole structure, delimiters included, without scrolling; a second click deselects it |
| Right click | selects it, then **Copy**, **Duplicate**, **Delete**, **Ask the assistant** |

**Structure selection.** A click in the margin, or keyboard expansion to several
whole lines, to a slide, a section or a block, does not select text: the lines are
painted as a block, in the colour of the bracket, and the cursor stays in place.
`Ctrl+C`, `Ctrl+X`, `Delete`, `Ctrl+D` and the assistant act on the structure.
`Esc`, a click in the code or a cursor move leaves it; typing leaves it and
inserts at the cursor, replacing nothing. The word, the expression and a single
line remain text selections.

The perimeters are those of the syntactic selection (same code): `Alt+Shift+←`
goes back to the selection from before the click. Lines keep their height and text
its behaviour; the margin takes a fixed width of five brackets, deeper levels
sharing the last one.

## Folding structures

The bracket of any multi-line structure starts with a small solid triangle, of its
colour, which folds it: teaching block, section, slide, div, fragment, code block,
comment, front matter. It points down when open, to the right when folded. The
triangle is only used to fold and reopen; the line below selects, and the brackets
of the enclosing structures keep their click area. Folded, only the first line
remains, followed by an ellipsis and the closing delimiter when present. The
triangle stays in the margin. Hover over the ellipsis to see the hidden line count,
click to select or deselect the structure, or right-click for the menu. Numbers
remain those of the file. The
button on the right of the pane header folds all structures shown, nested ones
included, then reopens them all, like that of the tree.

Folding only changes the display: neither the text, nor the file, nor the render,
nor the history. A folded structure remains whole:

- the ellipsis selects it entirely, and copy, duplication, deletion and
  the assistant apply to all its lines;
- on its first line, without a selection, `Ctrl+C`, `Ctrl+X` and `Ctrl+D` act on
  the whole structure;
- the keyboard arrows skip the hidden lines; `Delete` at the end of the first line
  and `Backspace` after the structure reopen it without erasing anything.

A structure reopens by itself when the cursor, a selection or a search result
enters it, and when its content changes. If Q2 finds a syntax error in the hidden
lines after the fold, it reopens too; an error already known at folding time
colours the ellipsis red. Folds are found again on returning to a slide and after
**Undo**, as long as the text of the structure is the same and has no error. They
are not saved from one opening of the window to the next.

The highlighting plugin hides the lines (`QTextBlock::setVisible`): without it, or
if Qt no longer offers the two methods that redraw the editor, there are no
triangles. The diagnostics of the render log are not linked to the editor and
therefore open nothing.

## Colours in the source

A small square precedes each `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, `rgb()`,
`rgba()`, `hsl()` and `hsla()` value, everywhere in the source, code included.
Named colours are not handled. These are not colours: link anchors (`](#fab)`,
`href`, `url()`), attribute identifiers (`{#add}`), HTML entities, a fragment
stuck to a word, short numbers outside a value (`slide #100`) and a CSS selector
at the start of a line (`#add {`). Q2 LSP (2.0.54) does not offer
`documentColor`: the detection is that of the highlighting plugin, which makes
room for the square by widening the preceding character; at the start of a line,
the square sits in the inner margin of the editor. The text, the file and the
history are not changed.

A click opens the shared picker of the shell (`src/ui/controls/ColorPicker.qml`):
saturation and lightness square, hue, transparency, value to type and eyedropper
(`hyprpicker`, which keeps the transparency). **Apply** (`Enter`) replaces only
the value, in its original notation, or in the one typed in the field, as one undo
step distinct from the preceding typing. **Cancel**, `Esc` or a click outside
change nothing, selections included. Applying leaves a structure selection, like
any change.

## Room to write under each slide

After the last content of each slide shown, the editor keeps the equivalent of
three empty lines where you can click and write directly. They are **virtual**:
nothing is added to the file until something is typed there. Writing on one of
them materialises that line and the empty ones above; the room is rebuilt below.
The empty lines the file already had count among the three and are kept.

- Their number is the one they would have once written. The other lines keep the
  number they have in the file: when several slides are shown, the same numbers
  can therefore reappear just after.
- The brackets and the selection block of a slide or section cover these lines.
  Copy, cut and duplicate do not take them.
- In a hidden slide, the room is before the closing `-->`; in a quiz, before the
  `:::` closing its last answer: what is written there stays in the slide.
- Empty lines left at the end of a slide are not saved, including those typed
  with `Enter` without writing anything afterwards.
- A slide created by typing its title in the editor does not give its room back to
  the previous slide before the selection is next displayed.

## Syntactic selection

`Alt+Shift+→` expands the selection to the next level containing it,
`Alt+Shift+←` goes back exactly through the previous levels. The stack is
forgotten as soon as the selection is changed otherwise or the text is modified.

Word → expression → code line or list item → paragraph → construct (code block,
div, comment: inside, then with its delimiters) → slide → section → teaching
block, markers included. Levels absent at that place are skipped.

When the level goes beyond the lines shown, the typing is saved and the view
widens to the slide or block; it stays wide when shrinking.

The selection is copied as text. If it is a slide, a section or a block, `Ctrl+D`
and `Delete` go through the structure operations; otherwise they act on the text.
The **Selection** scope of the assistant means the selected text when there is
some (a proposal only replaces it), and failing that the items chosen in the
structure.

**Where the levels come from.** `q2 lsp` (2.0.54) offers neither
`textDocument/selectionRange` nor `foldingRange`, and its outline only covers
heading lines; `q2 render --to json` requires a more recent Pandoc than that of
the machine. Workbench therefore combines, without a new parser:

- the semantic tokens of Q2 (keyword, string, URL, attribute, emphasis
  punctuation…);
- the pairs of parentheses, brackets, braces, quotes and backticks, which these
  tokens do not all delimit;
- the code blocks, divs and comments already tracked by `qmd.py`, and its tree of
  slides, sections and blocks.

Limits: in a code cell, no expression level beyond the tokens and pairs; an
emphasis that Q2 does not report (`***like this***`) goes from the word to the
paragraph; a link is only taken whole in the `[text](target){attributes}` form.

## Structural editing

The tree of Editor mode and Overview select and edit alike.

**Selection.** A click selects one row; `Ctrl`+click adds or removes one;
`Shift`+click or `Shift`+`↑` `↓` extends from the first one chosen; `Ctrl+A` takes
the whole presentation and `Esc` comes back to one row. A selected section or
block carries everything in it, folded or not: those rows are tinted. A selection
of several follows its slides when the file changes outside the application.

| Operation | Keys | Where it lands |
|---|---|---|
| Cut, copy | `Ctrl+X`, `Ctrl+C` | the QMD also goes to the system clipboard |
| Paste | `Ctrl+V` | after the selection, in this presentation or another; at the end when a presentation header is selected |
| Paste inside | menu | at the end of the selected block or section |
| Duplicate | `Ctrl+D` | after the selection |
| Move | drag, `Alt+↑` `Alt+↓` | one step: past a block as a whole, into the next section under its title |
| Delete | `Delete` | |
| Rename | `F2` | one slide, section or block |

- A cut writes nothing: its rows are dimmed until they are pasted, or `Esc` is
  pressed. The paste is then a move, in one undo step. It is refused if what was
  cut has changed meanwhile.
- A copy keeps the source as it was, even if the original is edited or deleted
  afterwards. A copied identifier (`{#id}`) already in use gets a `-2` suffix.
- The menu only offers what fits the selection.

**Drag and drop.** A line shows where the rows will go, at the depth they will
have; over the middle of a block or section they go inside it. `Ctrl`, held once
the drag has started or at the drop, copies instead of moving, and the label says
which. `Esc` gives the drag up, as does a change of the file. A column scrolls
when the pointer nears its edge, and the room under its last row is its end.

Some places are refused, with the reason on the label and no line: inside what is
being moved, and wherever a section (a level-1 heading) or a block would take
slides out of their section, or bring others in. Put a section before another
section or a block, or at the end.

### Between presentations

Slides, sections, blocks and selections of several go to another presentation by
drag (`Ctrl`: copy, in Overview) or by cut or copy then paste. The source is
written as it is: comments, quizzes, shortcodes, divs. An identifier already used
there gets a suffix. One undo step covers both documents and what was written
with them.

**Resources.** What the transferred slides name relative to their presentation is
made available to the destination: Markdown links and images, `image=`, `src=`,
`href=`, background attributes, `url()`, `video`, `embed` and `include`
shortcodes, and what an included file names.

- The relative layout is kept inside the destination's Quarto context; what would
  fall outside goes under its `content/`. A file both presentations reach, such as
  the `content/` shared by language variants, is not copied, nor is an identical
  one already there.
- A **different file of the same name** stops the transfer before anything is
  written. **Keep both** copies under a new name (`-2`) and rewrites the
  references transferred; **Use the files there** takes the destination's; a
  destination file is never replaced.
- A resource the source declares (`resources:`) is declared in the destination, in
  the `_metadata.yml` beside it when it keeps a list there, else in its
  `_quarto.yml`.
- Nothing is removed from the source. Code is never rewritten.
- A notice lists what was not resolved: missing files, paths built by a shortcode
  or read by code, keys of `meta` and `var`, bibliography, footnotes, extensions
  absent or of another version (never copied).
- The transfer is refused when an included file is missing or would need
  rewriting, when a file would be written outside the project, or when the two
  presentations cut slides at different heading levels.

## Blocks

The tree presents the opening slide (the title slide of the YAML, else the first
slide) as a **Cover** block. Nothing is written in the file; if another slide
comes first, it becomes the cover.

### Blocks

A block is a pair of comments, invisible in the render and readable in Zed. Its
title and description are comments of their own on the lines **right after** the
opening one, each optional:

```markdown
<!-- BLOC -->
<!-- title: Introduction -->
<!-- description: Introduce the learning objectives. -->

## First slide

<!-- /BLOC -->
```

A description may span several lines, the closing `-->` ending its last one or a
line of its own. The first line that is neither, a blank one included, ends the
metadata: a title comment further down is that of a slide. A block is told by
where it is and what it holds, never by its title.

The older `<!-- BLOC: Introduction -->` is still read; a title comment under it
is then the slide's. Existing files are not rewritten: such a block takes the
form above when it is renamed or described.

Blocks nest and are optional (`BLOCK` is read too). Q2 adds an empty slide for any
comment placed before the first heading: the application refuses to group or move
when it would have to write one there, and reports the case when another operation
leads to it.

## Slide titles

```markdown
## Title shown on the slide
<!-- title: Title in Structure -->
```

This comment, at the head of a slide, gives the name shown by **Structure**; it
changes nothing in the render. Without it, or if it is empty, the title comes as
before from the Markdown heading or the content.

- The title is typed in place. At the top of the code, as in Knowledge, a button
  appears when hovering the title (a double click on the title works too); in
  **Structure**, **F2**, **Rename** or a click on the title of the already selected
  row. `Enter` or leaving the field validates, `Esc` cancels. Blocks are renamed
  the same way.
- The comment is created or modified; the Markdown heading is not touched (it is
  modified in the code). An empty name removes the comment.
- Workbench writes it under the heading, under the `---`, or before the content of
  a slide with neither. Written by hand just above the heading, it is read too,
  except for the first slide of the document, where a comment placed there adds an
  empty slide.
- Moving, duplicating, copying, deleting or hiding the slide takes it along.
- A new slide (`Ctrl+N`, **New slide** completion) and the `BLOC` snippet add it
  empty, to be filled in.
- A Teaching quiz (`## Question` followed by `::: {.quiz}`) is a slide like the
  others: it is moved, duplicated, hidden and folded as a whole.
- A source slide that renders several (today the quiz) unfolds in **Structure**
  (`▶`, or `→`) into **Question** and **Answer**, each with its thumbnail; folded
  by default. Choosing a child shows its slide and places the cursor on its
  source. Any operation made on a child (move, duplicate, delete, hide, drag)
  applies to the whole quiz.
- The preview follows the cursor: an `.answer` block shows its answer, the rest
  the question. **‹ ›** go from one slide to the other; **Fragment − +** stay in
  the slide shown. The parts are described by `parts_of` (`qmd.py`).

No existing course is modified without renaming.

## Hiding a slide

By right click in the structure, **Hide slide** puts the whole slide in a comment,
and **Show slide** restores it (on a selection, a block or a section: all their
slides). A hidden slide stays in the tree, in italics, and is no longer rendered.

A section hidden as a whole (**Hide section**) stays a section of the tree. Its
title cannot be hidden alone, nor one of its slides shown without it: Q2 ignores
the comment, so the slides left would join the section before, and the operation
is refused. `{visibility="hidden"}` written on a level-1 heading hides the whole
section, as Q2 renders it.

```markdown
<!--
## Hidden slide

<!~~ its comments ~~>
-->
```

Since HTML comments do not nest, `<!--` and `-->` inside (including the `-->`
arrows of a diagram) become `<!~~` and `~~>`, then are restored on display. A
slide with neither heading nor `---` receives one. A comment written by hand in
the same form (`<!--` and `-->` alone on their line, heading first) is also
recognised as a hidden slide. The first slide of the file cannot be hidden: Q2
would add an empty slide.

## Writing and recovery

- Typing is saved after 600 ms of inactivity, atomically (temporary file,
  `fsync`, replacement).
- What is requested during a save (operation, undo, other view) is executed after
  it, in order, on the selection at the time of the request.
- An external change is reread. If it touches the lines being edited, nothing is
  overwritten: a banner offers to copy the typed text or to reload the file, a
  recovery copy is kept under
  `$XDG_STATE_HOME/quarto-workbench/quickshell/workbench/recovery/`, and the
  editor accepts no more input until the reload.
- An emptied selection leaves no line to find its place by: what is typed there
  is only written into the file as it was left. After an outside change it is
  kept as a conflict.
- A write to several files succeeds entirely or is undone. Resources are created
  first, then the file that gains text: if the machine stops between two writes, a
  transfer leaves the slides twice, never nowhere. There is no resume journal.
- If the backend stops, it is restarted (three times at most) and the unsaved
  typing is written. The undo history is then lost.
- The history covers typing and structural operations, including over several
  files; applying a proposal of the assistant is a step of its own. It refuses to
  overwrite an external change and does not survive the closing of the window.
- Undoing a [transfer](#between-presentations) removes the files it created and
  its `resources:` entries, leaving the rest of the configuration as it is now. A
  file changed since stays, as does one that another presentation refers to, or
  that another text of its Quarto context names (fragment, style, script,
  configuration, data): a copy is rather kept than removed. A path built by code
  is not recognised. Redo is refused if something else has taken its name. An external change to one of the documents
  takes the step out of the history, as for any edit.

### When a structural operation is refused

An operation moves ranges of lines. It is refused, with the line at fault, rather
than risking carrying off something other than the chosen slides:

- a code block, a comment or a `$$` formula is never closed;
- text follows a `<!-- /BLOC -->` without a heading or `---`;
- a new slide would remain inside an unclosed div;
- the result would not contain exactly the expected slides.

Typing in the editor is never refused for these reasons.

## Rendering and thumbnails

The Quarto context is copied under `$XDG_CACHE_HOME/quarto-workbench/`, the
presentation compiled there by `q2`, then captured by a headless Chromium.
Presentations of one context share that copy: one render runs at a time, and
each has its own page and `_files` folder.

**The copy** is kept and brought up to date before each render; it is not rebuilt.

- A file is copied when it is new or changed: other size or modification time,
  or changed since it was copied (change time). Configuration and resources are
  files like the others.
- What was deleted or renamed, or turned from a file into a folder or back, is
  removed first. A rename copies the file again.
- Not copied: `.git`, `.quarto`, virtual environments, `__pycache__`,
  `node_modules`, `dist`, `_output`, `_site` at any depth, and the
  `project.output-dir` of the context. Everything else of a project is,
  referenced or not: videos and datasets take their size twice on disk, and a
  context over 3 GiB is refused.
- A document without `_quarto.yml` has a copy of its own: the document, the
  loose styles, scripts and images beside it, `content/`, `image/`, `images/`,
  `_extensions/`, `style/`, and the files it references at or below its folder
  (through included `.qmd` files too).
- A symbolic link is followed when it stays inside the context and does not
  point to a folder on the way to the link. The root `_extensions/` is the
  explicit exception. Workbench resolves it to its physical directory, keeps
  `_extensions/` in the copy, and confines links inside it to that directory.
  The render log lists refused links. The 100,000-entry and 3 GiB limits include
  extensions. An extension revision that changes during preparation is refused
  and can be rendered again from the new revision.
- The sources are only read. Code run by a render works in the copy, but what it
  writes by an absolute path is not contained.
- Extension saves, additions, removals and renames invalidate the renders and
  thumbnail indexes of the presentations using that directory. Workbench
  batches nearby events, watches a shared physical directory once, and refreshes
  the current deck and visible thumbnails without executing cells. Other
  resource changes are taken up on the next render (`F5`).

Measured on 25 December 2026 (ext4, no reflinks): on the Big Data lectures
(about 125 MB), a render takes 0.12 s at most with an empty copy and 50 to 80 ms
after, in either layout, thumbnails not counted. On a synthetic centralized
project of 3,600 files and 2.9 GB, of which 0.5 GB of old output: the first copy
takes 0.4 s to return and the disk then writes it behind; an up-to-date check
takes 50 ms. `q2` itself rewrites the declared `resources` into the output at
every render. The
render writes nothing in the course.

**Thumbnails are captured on demand**, one at a time: those of the rows on screen
(with a few around them), in the tree or in Overview, and of the slide shown
and its neighbours. Each request replaces the previous one, so what has been
scrolled past is given up. A presentation shown in Overview that is not the
active one is rendered when its slides come into view. `F5` renders the
presentations in view again, which takes up a changed image, style or
configuration.

**Thumbnails** are captured from the last deck of a presentation, rendered
without execution when there is none or it is out of date. The cache is keyed by
rendered content and the size and date of the resources; it keeps 4,000 images and
256 MB at most, the least recently asked for going first. After an error, the last
valid thumbnails remain shown, else `…`. The "live" button of the preview, or a
double click, opens the slide in an interactive Chromium window.

### Code execution

Every render leaves executable code cells unexecuted (`q2 render --no-execute`):
opening a folder, choosing a presentation, saving, an outside change, previews,
`F5` and **Present**. Cells are shown as code, without output.

**Render with execution** (`Ctrl+F5`), beside **Render again** under the
preview, saves the typing and runs the cells of the active presentation **once**. Nothing is
remembered. If the file changes before the render starts, nothing is run.

The computed result stays until the next render of that presentation, which shows
the cells as code again: a save, choosing it again, an outside change, `F5`.
Until then **Present** opens it, and its thumbnails show the
outputs; cached ones may still be shown at the next opening, until the first render
replaces them. A non-executing render does not reuse computed outputs, except
those a notebook stores.

**This is not a sandbox.** It concerns code cells only. Every render still runs
what the project itself configures: `pre-render` and `post-render` scripts, Lua
filters and shortcodes, and those of its extensions, such as the Teaching ones.
The JavaScript of a deck runs in the capturing Chromium, which may read local
files. These are not confined to the render copy. Do not open a Quarto project
you do not trust.

A capture shows the settled slide: transitions are cut and the effects drawn over
the page, such as confetti, do not appear in it. A slide with a video, `iframe` or
canvas gets a short additional delay. Thumbnails already in cache remain as they
are until their slide changes.

## Presenting

**Present** opens a normal window on the first slide; full screen is chosen there
(`F11`). It saves the typing in progress, then opens the last render if it matches
the document. Otherwise it compiles first, without execution, and opens as
soon as the render is ready. If the compilation fails, or if another document is
opened meanwhile, nothing is launched and a message says so. Layout and selection
do not change. The window has its own Chromium profile (`present`); that of a
previous presentation, still open, is closed first. As for the render state, an
image or a style modified alone does not make the render stale: recompile with
`F5`.

## Assistant

The context menu above the prompt shows the active scope. **Project** uses the
current Quarto compilation root and sends a bounded outline of its presentations
for comparisons and planning. Choose a narrower scope to request a reviewable
edit. **Slide**, **Selection**, **Block** and **Lecture** choose the QMD sent with
the request, together with the
names of the selected resources (a single image is attached). **Review changes**
uses the same guarded write as typing. Non-contiguous selections and excerpts
over approximately 15 KB can be discussed without offering a replacement.

**Extensions** uses the `_extensions/` directory of that compilation context and
is disabled if the directory is absent or inaccessible. Hover over the context
selector to see the logical path, the physical directory if different, and any
Git worktree boundary. In **Extensions**, Codex can call Workbench tools to
list, read and search sources and inspect local Git history and working diffs.
The transport uses the same app-server tool protocol as Organide. The Codex
process stays in the existing isolated provider sandbox. The Workbench tools
check paths and keep proposed changes in memory until **Review changes** is
applied. They can replace several existing UTF-8 sources or create files in
existing directories, with one review and the existing guarded transaction.
Qualification checks staged whitespace and Python syntax, and uses the installed
Node.js or Lua compiler for supported JavaScript or Lua syntax. General shell
execution, commits, pushes, deletions and crossing nested Git worktree
boundaries are outside this tool profile.

Claude and Codex requests with attachments use the excerpt workflow in
Extensions. Those requests include a bounded inventory and source excerpts
and can propose a replacement for one included file. The Claude adapter
currently disables tools and MCP servers. The editorial scopes continue to
use the structured-response adapters.

Each conversation stays with the physical project or extensions directory where
it started. Projects using the same physical extensions directory see the same
Extensions conversations. Switching mode, tab or project leaves the current
request attached to its original conversation. Closing an assistant tab keeps
it available through **Reopen last assistant** in the **+** menu. Workbench saves
drafts, history, the provider choice and the last open conversation per context
in a private XDG state file outside the sources. Attachments, credential files,
temporary document analysis and pending write proposals are excluded from that
file. Workbench retains up to 40 exchanges per conversation.

Workbench reuses the local Claude and Codex logins and runs one provider request
at a time. The local worker starts in the conversation's directory. The provider
itself runs in the existing tool-free sandbox and receives only the explicitly
prepared input and bounded conversation history. The adapters use ephemeral
provider turns, so restoration uses Workbench history. Extension review does
not run repository commands or propagate changes. A shared physical directory
naturally makes an approved edit visible to each project that references it.

Without a login, the assistant offers to sign in: in the browser, or in a
terminal tab of the dock (**Continue in Terminal**, a device code for Codex) that
runs the provider's own command. The login is checked once that command ends.

## Installation

```sh
./install          # or current/install, from an already installed version
./install --check  # read only
```

Run the installer on Arch Linux from a checkout or an extracted release archive,
under your user account. The terminal reports each completed phase, warnings and
failures. The installer:

1. checks [the system packages](../distribution/packages.arch) and prints the
   `sudo pacman -S --needed …` command if required packages are missing;
2. takes an exclusive installation lock and stages a content-addressed release
   under `$XDG_DATA_HOME/quarto-workbench/releases/`;
3. reuses compatible native plugins, or builds the highlighter and patched
   QMLTermWidget locally. Both paths test module loading in an isolated offscreen
   Quickshell. The first build downloads the pinned QMLTermWidget sources if
   absent from the cache;
4. copies any missing data from the former dotfiles Workbench as described below;
5. creates `share/quarto-workbench.desktop` inside the staged release as a
   relative link to the desktop file under `distribution/desktop/`. It
   prepares the stable command and desktop links, then switches `current`
   with a single rename. An already open window continues using its release.

Run `./install` from the new archive to update. The extracted archive can be
removed after installation. An unsuccessful activation keeps the existing
`current` and removes any launcher links created by that attempt. Existing
foreign paths at the launcher or desktop entry are reported and preserved.
Successful copies of legacy data remain available if a later phase fails.

To return to a retained release, run its `install` from
`$XDG_DATA_HOME/quarto-workbench/releases/<hash>/`, then reopen Workbench.
The retained releases and plugin builds may still be in use by open windows.
The pre-harmonization installer can prune older releases and plugin builds.

Use `./install --check` from the archive or active installation to compare the
release contents, verify both launcher links and probe the native plugins.
Verification leaves the installation and user profile unchanged. Installation
diagnostics and compiler output go to `install.log` and `build.log` in
`${XDG_CACHE_HOME:-$HOME/.cache}/quarto-workbench/`.

`q2` (Quarto 2) is not installed by Workbench: it is a program of the machine,
provided by the dotfiles or its
[official release](https://github.com/quarto-dev/q2/releases). Workbench was
qualified with 2.0.54.

After an update of Qt or Quickshell, `./install --check` fails: running
`$XDG_DATA_HOME/quarto-workbench/current/install` again recompiles the plugins.
The compatibility of Quickshell with Qt (rebuild of the package) is not handled
here.

`claude`, `codex`, Zed and `kitty` remain programs of the account.

### Locations

| Content | Path |
|---|---|
| Assistant settings | `$XDG_CONFIG_HOME/quarto-workbench/ai/settings.json` |
| State, recovery, provider choice, favourites | `$XDG_STATE_HOME/quarto-workbench/` |
| Renders, thumbnails, Chromium profiles, compilation log | `$XDG_CACHE_HOME/quarto-workbench/` |
| Installed application, compiled plugins | `$XDG_DATA_HOME/quarto-workbench/{releases,current,plugins}` |

The Claude and Codex logins (`~/.claude`, `~/.codex`) are those of the account.

**Exception: the lock of file operations.** The long operations of the explorer
keep `$XDG_RUNTIME_DIR/dotfiles/files-operations/`, that of the dotfiles bar, so
that a single long file operation runs at a time on the account. To be renamed
when the bar no longer needs protecting. Their persistent journal is specific to
Workbench: the bar no longer takes over the display of an operation started here.

Interoperability contracts, besides that lock:

- copied and cut files use `x-special/gnome-copied-files`, the clipboard type of
  Nemo and Nautilus; `text/uri-list` is also accepted;
- `.dotfiles-partial-*` and `.dotfiles-moving-*` name a copy being built and a
  moved source being checked, the same names as in the Files panel of the bar.

### Data of the former Workbench

`install` **copies** without deleting or overwriting anything: `state.json`, the
assistant settings and choices, `files.json` (favourites and sorting) at the first
installation; the `recovery/` copies at each run. Afterwards the two data sets live
separately.

## Snippets

A prefix followed by **Tab** expands, at the indentation of the line.

| Prefix | Expansion |
|---|---|
| `frag`, `fit`, `bloc` | `.fragment` div, `.r-fit-text`, or class to type |
| `python` | `{python}` code block |
| `comment` | `<!-- -->` comment, cursor inside |
| `cols` | two columns and their widths |
| `column` | two columns at 50 %, the cursor going from one to the other |
| `image`, `header`, `BLOC`, `/BLOC` | image, front matter, start and end of a block |
| `chrono`, `space`, `tab`, `gap` | shortcodes with a value |
| `=`, `-`, `+`, `$`, `->` | `equal`, `minus`, `plus`, `dollar`, `arrow` shortcodes |
| `p`, `s` | `{}` and `[]`, cursor inside |

- **Tab** goes to the next field, **Shift+Tab** to the previous one. **Esc**, or a
  move out of the field, ends the guided input.
- A prefix made of letters does not expand at the end of a longer word; a symbol
  must be alone or preceded by a space.
- In a field with no default value (the body of a column), a prefix expands first;
  the remaining outer fields follow.
- An open completion list keeps priority over Tab. With neither prefix nor field,
  Tab indents.
- The expansion is a distinct undo step: **Ctrl+Z** gives back the typed prefix.
  Like any undo, it puts the cursor back at the start of the selection.

The definitions are in `src/workbench/editor/snippets.json`, reread at each change:
`"prefix"` and `"body"` (one line per element), with `${1:default}` and `$1` for
fields, `$0` for the last one, a same number for a copied field and `\\$` for a
dollar (written in the JSON). They were taken from the Zed extension on
24 December 2026 and now evolve on their own.

`BLOC` inserts `<!-- BLOC -->`, the opening of an untitled [block](#blocks).

## Source highlighting

The syntax is that of Quarto 2: a persistent `q2 lsp` process, started by the
backend, provides the tokens and `QmdHighlighter` paints them. Workbench has no
QMD grammar for highlighting.

- The whole document is analysed, with the editor content in place of the lines
  shown: a selection keeps its context (code block, div, comment, front matter).
- The request leaves 80 ms after typing, without blocking the interface; only the
  answer to the text still shown is applied.
- A syntax error stops the analysis of Q2 at its line. From there on, each line
  keeps its colours as long as its text still holds those positions, including
  after inserting or deleting lines. An error located before the selection makes
  the selection analysed alone.
- Two local rules complete Q2: `BLOC` markers and HTML comments, even unclosed.
- The colours are those of the Bulle theme of Zed (`syntax*` tokens of
  `Config.qml`, compared with the theme by the tests); block markers stay golden.
  The categories are those of Q2: in embedded code, they can differ from those Zed
  gets with its own grammars.
- If `q2 lsp` does not answer, a message reports it and only the two rules remain.
  After three failures in a row, it is not restarted until the window is reopened.

Not coloured by Q2: running text, tables, `:::` (outside attributes, as in Zed)
and C, C++, GLSL or LaTeX code.

Remaining differences with Zed, for lack of finer tokens in `q2 lsp` (2.0.54):

| Construct | Zed | Workbench |
|---|---|---|
| `{{<` and `>}}` | blue | green, like the name |
| Arguments of a shortcode | strings in blue, numbers in magenta | green: the shortcode is a single token |
| Text of a `[…]{.class}` span | blue | text colour |
| Key, value and identifier of an attribute | distinct shades | lavender, a single token |
| Python method call (`plt.show`) | green | lavender |

They are not compensated by local rules.

## Responsiveness

Three rules keep the editor immediate on a document of a thousand lines. Respect
them when modifying it.

- **The plugin reports the text only once** per colouring or folding (a single
  edit block). Reported line by line, the editor went through the whole document
  as many times, and the window froze for some twenty seconds.
- **Reading `field.text` copies the whole document**: read it once, never in a
  loop over lines, structures or folds.
- **Scrolling repositions nothing**: only the line numbers change. Guides only
  have delegates near the screen.

Measurements of 24 December 2026, offscreen window with software rendering, on a
copy of the Big Data lectures (English CM1, 1,148 lines). Longest freeze of the
graphics thread, before → after:

| Interaction | Before | After |
|---|---|---|
| Slide → whole file | 21 s | 65 ms |
| Change of document, whole file | 18 to 31 s | 70 ms |
| Fold everything | 12 s | 22 ms |
| Leave a folded file, then come back | 6 s and 30 s | 20 and 70 ms |
| Typing, folded file | 13 s | 23 ms |
| Continuous typing, whole file | 170 ms | less than 16 ms |
| Scrolling, whole file | 32 ms | less than 16 ms |

Over the whole scenario, the window process goes from 245 s to 7 s of CPU and
from 427 to 187 MB. Opening a folder (0.6 s) and navigating between slides were
already immediate and remain so. The backend (analysis 1 ms, structures 2 ms,
highlighting 20 ms) and `q2` (60 ms) run outside the graphics thread. A thumbnail
capture goes from 260 to 116 ms: a lecture of 92 slides is captured in 10 s
instead of 24.

After consolidation (same machine, offscreen window, copy of the five lectures),
longest freeze before → after: whole file 66 → 65 ms, fold everything 30 → 20 ms,
unfold everything 41 → 37 ms, typing 16 → 20 ms, typing in a folded file
38 → 43 ms, change of document 54 to 76 → 54 to 80 ms. Everything stays under
100 ms.

### Overview at scale (25 December 2026)

Approximate measurements from offscreen runs with software rendering, on 800
synthetic slides in five presentations and on a copy of the four Big Data
lectures (293 slides). A dash indicates a measurement that was not recorded.

| Measure | 800 slides | Big Data |
|---|---|---|
| Overview shown after opening the folder | 0.2–0.27 s | — |
| Overview mode switch, rows rebuilt | 10–30 ms | 8–15 ms |
| Overview mode switch, layout complete | 35–60 ms | 20–35 ms |
| First capture of the visible Contact Sheet thumbnails | — | 4.5–5 s |
| Longest interface gap during Timeline scroll and zoom | 60–70 ms | about 30 ms |
| Longest interface gap during Overview mode switches | 50–60 ms | — |
| Timeline slide cells instantiated | 85 | — |
| Window / Chromium memory (PSS) with thumbnails | 230–250 / 310–340 MB | about 200 / 750 MB |

Synthetic slides are a few lines of text; real ones weigh about 25 KB each.

## Limits

- Thumbnails of a presentation other than the active one need one render and one
  page load before its first image; the one Chromium page serves them in turn.
- Titles are cut short when several columns share a narrow window.
- A folder with many presentations creates one track or column for each, on screen
  or not.
- Changing the mode of Overview renders nothing: a changed image or style shows
  in the other presentations after `F5`.
- Sections have no segment or count of their own in Overview, and are not folded
  there; the hierarchy is that of **Structure** in Editor.
- A [computed result](#code-execution) is not kept: the next render replaces it.
- Typing in the name of a row is not covered by the offscreen tests; real mouse,
  touchpad and screen are to be tried in a graphical session.
- No interactive preview built into the window (Qt WebEngine unavailable).
- References to files outside the Quarto context (without `_quarto.yml`, outside
  the folder of the document) are not followed by the render copy. Nor is, in
  that last case, a file only named by a stylesheet or a YAML key, in a folder
  not listed above.
- A project is copied whole (3 GiB at most); see
  [the copy](#rendering-and-thumbnails). Copies of projects moved or removed
  stay in `$XDG_CACHE_HOME/quarto-workbench/render` until it is emptied.
- Presentations are not searched in folders named `archive`, `dist`, `_output`,
  `_site`, `venv` or `node_modules`, nor through symbolic links to folders.
- Changes in files outside the searched folders or behind symbolic links are
  generally observed on the next explicit render. The compilation context's
  `_extensions/` directory is watched even when it is a link. Watch coverage is
  bounded to 4,096 directories and the available inotify watches.
- Shared themes, images and other resources linked from outside the compilation
  context remain outside the render copy. The external-directory exception
  applies to the project's `_extensions/` root.
- Only `_quarto.yml` marks a context, not `_quarto.yaml`.
- Under a project whose format is `revealjs`, a `.qmd` that is neither included
  nor recognised as documentation, and declares no format, is listed: declare its
  format, or leave it out with `project.render`. Conversely a deck kept in `docs/`
  must declare its format to be listed.
- Included fragments are not listed or edited in Workbench, and are not expanded
  in **Structure**: slide headings in a fragment show in the deck only, with the
  "could not be matched" warning. A change to a fragment alone does not trigger a
  render (`F5`).
- Presentation detection reads the YAML keys as usually written, without a YAML
  parser, and ignores Quarto profiles.
- Suggested shortcodes are those used in the presentations of the context, not
  read from the Lua definitions.
- Without `qt6-imageformats`, thumbnails are in JPEG instead of WebP.
- Folding relies on two internal methods of `TextEdit` (Qt 6.12), called by name.
  If a Qt update removes them, folding disappears without any other effect, and
  the `folding` scenario of the bench fails.
- The structural model only reads what is needed to cut the slides. It was
  confronted with `q2` 2.0.54; after a `q2` update, the "could not be matched"
  warning signals a gap.
- `slide-level` is read in the document, then in `_quarto.yml`, not in
  `_metadata.yml` nor in a profile.
- Without the published plugin, the source is neither coloured, nor decorated, nor
  foldable; the syntactic selection stays complete. After a plugin update,
  `./install` must recompile it before the window is reopened.
- The resource preview reads neither video nor sound. A PDF requires
  `qt6-webengine`, checked by `./install`.

## Validation

See the [data preservation contract and production acceptance](data-preservation.md)
for recovery instructions and open preservation work.

Tests, from the root of the repository:

```sh
python3 -B tests/workbench/test_workbench.py
python3 -B tests/terminal/test_terminal.py
python3 -B -m unittest discover -s tests/preservation
python3 -B tests/integration/workbench/run.py --plugins "$workbench_qml_imports" --profile full
python3 -B -m unittest discover -s tests/assistant
python3 -B tests/assistant/test_ai_confinement.py
python3 -B -m unittest discover -s tests/files
node tests/assistant/test_context.mjs
python3 -B -m unittest discover -s tests/benchmarks/zoom
tests/distribution/install.sh
```

The `-s` argument selects one suite from the repository root. See
[desktop qualification](data-preservation.md#desktop-qualification) for the
separate offscreen recovery scenario.

`--plugins` receives the import path assembled by the installed launcher
(`<build>/terminal-resources:<build>/qml`). Without it, the colour, folding and
sign-in scenarios do not run: that is not a qualification.

### Interface profiles

`run.py` runs each scenario in its own window and temporary directory, several at
a time: a quarter of the CPU threads, 6 at most (`--jobs`). One line per scenario;
a failure also gives a directory holding the traceback and the log. On 25 December 2026 (32 threads) the full profile took 24 s with 6,
8 or 12 at once, 33 s with 4, 63 s with 2 and 2 min with 1: beyond 6 it is the
length of the longest scenario, `main`.

The scenarios speak to the window over one socket each (`SocketServer` in the
test `shell.qml`, to the functions of its `IpcHandler`). A request is answered
once what it changed is laid out, so the next one may click on it.

| Profile | Command (after `--plugins …`) | What it covers |
|---|---|---|
| Smoke | `--profile smoke` | Startup, first render, save, undo |
| Targeted | `--only columns,quiz` (names: `--list`) | The scenarios named; each is self-contained |
| Full | nothing | Every scenario but `smoke`, whose assertions `main` opens with |
| Real project | `--project <folder>` | A copy without render caches: every presentation renders, both modes, narrow window, restart, files unchanged |

`assistant_contexts` uses temporary projects and a simulated provider. It
asserts isolation by context, late replies, reopening, restart, the review
guard, extension aliases and Git boundaries, scoped invalidation, and a real
Quarto render through a shared shortcode. No credentials or screenshots are
needed.

`central` covers a centralized project: detection, shared context, resources,
renders and failures per presentation, transfers and restoration. `discovery`
covers the changes made under an open window, and the way from Overview to a
slide and back. `execution` records what `q2` is asked: code cells run for
Render with execution alone. `modes` covers the Timeline and the Contact Sheet:
alignment and scale, the shared selection and preview, block descriptions,
operations across tracks, the presentations shown, the splitter. `time` covers
adaptive track heights, native thumbnail proportions, hidden-slide markers, block budget
allocation and live duration editing with undo and redo. `sheet` covers the
blocks of the Contact Sheet and the rendered and source numbers in the tree;
`numbering` covers a 92-page deck with a three-page quiz and a failed render;
`indicators` covers the counts, after edits, undo, outside changes and
transfers. With `--project`, Overview is also qualified on the copy: tracks
aligned on one scale, counts checked against the files, sections restructured and
restored, a block transferred with its resources, undone and redone, a
presentation added and removed, a slide opened in the editor. `scale` generates
800 slides, checks virtualization on both axes and prints startup, mode switching,
memory, capture, scrolling and zooming figures.

Profiles and selections add up: `--profile full --project <folder>`, and the
project then counts as one more scenario in the total. The folder given is only
read.

### Timeline responsiveness (O.11.P)

These historical measurements refer to the former Slides and Time views.

The native offscreen window used Qt Quick's software renderer on a Ryzen 9
9950X. The driver scheduled input at 16 ms intervals for 17 seconds per pass.
It scrolled horizontally, changed zoom, selected slides with the preview open,
toggled axes, updated duration drafts, filtered presentations, moved the preview
splitter and paused for two seconds. O.10 (`dc41742`) ran the operations it
supports. The same 800-slide project and a temporary copy of Big Data were used
on each revision. Cold passes began with an empty thumbnail directory. Warm
passes retained captured thumbnails and could still request uncached slides.
The functional `time` scenario separately drives the resize handle and verifies
the transactional commit, undo and redo.

Measurements below are p95 / p99 / maximum in milliseconds. GUI gaps are
intervals between timer deliveries. Frame intervals come from Qt's
`frameSwapped` during continuous scroll and zoom phases. Qt Quick can stop
rendering when there's no change to draw. Including such intervals as frame
costs would treat the deliberate idle periods as freezes. Big Data's original
metadata produces zero-time marks in Time mode, including long periods without
a changed frame.

| Course | Revision | Axis | GUI gap cold | GUI gap warm | Scroll/zoom frames cold | Scroll/zoom frames warm |
|---|---|---|---|---|---|---|
| 800 slides | O.10 | Slides | 23 / 44 / 50 | 25 / 38 / 44 | 28 / 41 / 62 | 33 / 51 / 60 |
| 800 slides | O.11 | Slides | 30 / 40 / 50 | 30 / 41 / 49 | 32 / 50 / 62 | 24 / 26 / 32 |
| 800 slides | O.11 | Time | 26 / 39 / 51 | 29 / 41 / 48 | 23 / 25 / 29 | 26 / 30 / 41 |
| 800 slides | Corrected | Slides | 19 / 28 / 36 | 20 / 29 / 37 | 21 / 24 / 26 | 20 / 25 / 26 |
| 800 slides | Corrected | Time | 22 / 31 / 39 | 23 / 30 / 35 | 23 / 25 / 30 | 23 / 25 / 27 |
| Big Data | O.10 | Slides | 20 / 27 / 32 | 20 / 28 / 33 | 22 / 27 / 44 | 19 / 24 / 36 |
| Big Data | O.11 | Slides | 25 / 31 / 37 | 24 / 31 / 39 | 25 / 33 / 57 | 23 / 27 / 31 |
| Big Data | O.11 | Time | 19 / 26 / 32 | 19 / 26 / 32 | 22 / 94 / 171 | 22 / 23 / 24 |
| Big Data | Corrected | Slides | 18 / 21 / 26 | 18 / 21 / 27 | 22 / 25 / 27 | 19 / 24 / 26 |
| Big Data | Corrected | Time | 17 / 19 / 31 | 17 / 19 / 29 | 23 / 42 / 171 | 21 / 23 / 26 |

A second Big Data copy received 90-minute presentation targets solely for the
benchmark. Two cycles over 33 seconds exercised populated Time tracks.

| Revision | GUI gap cold | GUI gap warm | Scroll/zoom frames cold | Scroll/zoom frames warm |
|---|---|---|---|---|
| O.11 | 25 / 34 / 52 | 25 / 34 / 49 | 24 / 27 / 30 | 23 / 27 / 29 |
| Corrected | 20 / 26 / 32 | 20 / 26 / 31 | 23 / 25 / 33 | 21 / 25 / 33 |

In the instrumented 800-slide pass, selections on O.11 rebuilt both structures
and invalidated the Timeline's timing bindings. The 25 selection callbacks
took 708 ms in aggregate (37 ms maximum). After the correction, 31 callbacks
took 208 ms (10 ms maximum). The largest O.11 gap in the 800-slide runs was
51 ms just after a deferred filter update. A 50 ms gap during Slides selection
followed an input callback that itself took 43 ms. After the correction the
largest gap was 39 ms, also following a filter update. Corrected idle gaps
were at most 21 ms on the 800-slide project.

| Instrumented 800-slide pass | O.11 | Corrected |
|---|---:|---:|
| Structure rebuilds, total GUI time | 82 / 1,027 ms | 18 / 330 ms |
| Timeline row grouping, total GUI time | 41 / 203 ms | 18 / 66 ms |
| Duration allocations, total GUI time | 197 / 64 ms | 81 / 23 ms |
| Cumulative geometry | 98 binding invalidations | 81 track calculations / 7 ms |
| Slide delegates created / destroyed | 16,078 / 16,145 | 1,566 / 1,581 |
| Track delegates created / destroyed | 72 / 72 | 9 / 9 |
| Adaptive layout invalidations | 164 | 142 |
| Messages sent / received | 189 / 160 | 215 / 164 |
| Maximum send / receive callback time | 1 / 2 ms | 1 / 2 ms |
| Thumbnail loading-to-ready maximum | 20 ms | 14 ms |
| Thumbnail capture p95 / maximum, backend worker | 120 / 221 ms | 118 / 213 ms |

In the instrumented Time pass with continuous duration drafts, allocation
went from 502 calls in 204 ms to 143 in 90 ms. Cumulative geometry went from
156 whole-Timeline calculations in 80 ms to 143 per-track calculations in
22 ms. The two longest O.11 Time gaps in this pass followed 49 and 45 ms
selection callbacks. The corrected Time pass peaked at 46 ms during an axis
switch and sampled at most 120 live slide delegates.

The counter passes used the same interaction schedule as the timing passes. Counts
can vary with how many ticks the window can service. Identical consecutive
thumbnail-priority requests occurred (10 before, 39 after). Sending and receiving
them stayed within the callback times above. Preview message handling was below
the one-millisecond clock resolution. Rendering could take about 1.4 seconds
and individual Chromium captures exceeded 200 ms on the worker. Neither
coincided with a GUI gap of a comparable size. Qt's software renderer exercised
image decoding and drawing. The image readiness timings include decode queue
time. GPU texture upload and physical display presentation timing require a
graphical run.

Across the four corrected 800-slide passes, the sampled delegate maximum was
110, GUI process CPU was 29–41% of one core, and end-of-pass GUI PSS was
174–214 MiB. On the original Big Data copy corrected passes used 16–37% of one
core and 156–191 MiB of GUI PSS. PSS is an end-of-pass sample. Chromium is a
separate process family and used 364–647 MiB on the corrected Big Data runs.
The 800-slide scroll/zoom p95 of 20–23 ms exceeds the 16.7 ms target. Its p99
of 24–25 ms meets the 33.3 ms target in these passes. The full profile’s rapid jump and zoom sequence recorded a 59 ms gap. The
software runs did not reproduce the reported multi-hundred-millisecond GUI
freezes.

### Ctrl+wheel thumbnail audit (O.11.P2)

The pre-change reference is `9332689`. Each pass used 17 seconds of QtTest
Ctrl+wheel events with repeated zoom in and out, crossing the picture threshold
and pausing between bursts. The 800-slide project ran on Slides. A temporary
Big Data copy with 90-minute YAML targets ran on Time. Both used the native
plugins and Qt Quick's offscreen software renderer on a Ryzen 9 9950X.
Cold passes began with no thumbnail files. Memory-warm passes repeated in
the same process. Disk-warm passes restarted Qt Quick with the thumbnail
directory intact. Some warm passes still contained slides that needed
Chromium, so the exact file counts and worker timings matter.

Each frame entry is a `frameSwapped` interval during active wheel input
within one burst. It includes the cadence of the input script and QtTest
dispatch. GUI timing is a separate 16 ms heartbeat spanning the entire pass.
Times are p95 / p99 / maximum in milliseconds.

| Project and cache | GUI before → after | Active frames before → after | App CPU before → after |
|---|---|---|---|
| 800 slides, cold | 19 / 21 / 26 → 18 / 19 / 28 | 41 / 43 / 47 → 41 / 43 / 45 | 35% → 22% |
| 800 slides, memory warm | 19 / 21 / 24 → 19 / 23 / 60 | 41 / 42 / 43 → 42 / 47 / 98 | 45% → 28% |
| 800 slides, disk warm | 19 / 20 / 26 → 19 / 21 / 27 | 41 / 42 / 43 → 41 / 43 / 47 | 44% → 30% |
| Big Data, cold | 19 / 21 / 32 → 17 / 19 / 29 | 41 / 42 / 44 → 41 / 44 / 45 | 26% → 22% |
| Big Data, memory warm | 20 / 21 / 24 → 20 / 22 / 26 | 41 / 42 / 45 → 42 / 45 / 47 | 32% → 25% |
| Big Data, disk warm | 20 / 22 / 26 → 18 / 22 / 32 | 40 / 42 / 45 → 41 / 45 / 48 | 34% → 23% |

App CPU is relative to one core. End-of-pass app PSS across the synthetic
passes was 216–223 MiB before and 188–212 MiB after. On Big Data it was
183–189 MiB before and 175–182 MiB after.

The largest corrected synthetic memory-warm GUI gap was 60 ms, overlapping
a 98 ms frame interval during active zoom. There were no Timeline image
admissions or Chromium completions logged near that interval. Its cause is
unattributed. A separate five-second probe with Qt's scene graph logging saw
software frame processing at 3 / 4 / 5 ms (p95 / p99 / maximum, including
startup and settling). That probe populated no GPU textures. The GPU driver,
threaded rendering and physical frame presentation remain unmeasured.

| Project and cache | Source attaches before → after | Peak attaches per 16 ms before → after | Peak queued after | Disk files before / after |
|---|---:|---:|---:|---|
| 800 slides, cold | 1,157 → 49 | 96 → 2 | 11 | 0–95 / 0–40 |
| 800 slides, memory warm | 2,708 → 113 | 100 → 2 | 26 | 95–99 / 64–86 |
| 800 slides, disk warm | 2,765 → 175 | 80 → 2 | 85 | 99–99 / 86–96 |
| Big Data, cold | 457 → 48 | 7 → 1 | 9 | 0–55 / 0–36 |
| Big Data, memory warm | 1,077 → 93 | 49 → 1 | 26 | 55–68 / 57–61 |
| Big Data, disk warm | 1,229 → 111 | 49 → 1 | 61 | 69–88 / 61–74 |

A source assignment counts when a delegate attaches a nonempty URL. Repeated
assignments include valid reuse and carry no guarantee of another decode.
In the baseline synthetic disk-warm run there were 2,765 attachments for 99
distinct files, 1,586 transitions through `Image.Loading`, and no Chromium
captures. Some 600 status transitions cleared the image. Status signals can
arrive on either side of source changes, so they cannot identify every obsolete
decode. Up to 76 distinct baseline URLs appeared in flight in this sample.
The candidate admits one Timeline source per timer turn and tracks one
in-flight image; its remaining queue contains only live, eligible delegates.
Qt still owns pixmap sharing and eviction for duplicate URLs. A recycled
delegate loses its queued or admitted source when its thumbnail changes.

Cold Chromium capture included navigation within the deck and file output.
Baseline cold capture p95 / max was 121 / 148 ms on the 800-slide copy and
142 / 235 ms on Big Data, on the backend worker. Some disk-warm Big Data
captures exceeded 250 ms and missed files continued to fill after zoom.
Separately, 495 warm file reads and decodes with Qt's `QFile` and
`QImageReader` at 480 px gave 0.019 / 0.030 / 0.040 ms for reads and
1.406 / 1.622 / 8.316 ms for decode (p95 / p99 / max). This isolated test used
thumbnail files on the test filesystem with a warm OS page cache. In the
running app, delay from `Image.Loading` to `Ready` also includes the Qt
worker queue and event delivery. In the synthetic disk-warm pass it reached
73 ms before scheduling and 7 ms after.

Asynchronous local `Image` and fixed `sourceSize.width: 480` were already
in use. Changing display geometry does not change the decode size. Qt can
therefore reuse a decoded pixmap, while scene graph texture creation and
upload are separate work. Timeline keeps a delegate's admitted image if its
slide stays the same, suppresses new Timeline admissions during Ctrl+wheel,
and resumes after 125 ms of quiet. Admissions are paced at 16 ms, selected
then visible then neighbors. The renderer's existing latest-wanted queue
drops the zooming viewport temporarily while retaining the current preview
and its ordinary requests. An already-running capture can finish. Across
candidate passes, source admission to ready took at most 8 ms. The last
admission before the next zoom burst followed the settle signal by up to
608 ms, including waiting for files to arrive. The scheduler deliberately trades thumbnail completeness for
interaction. See [Qt Quick image performance](https://doc.qt.io/qt-6/qml-qtquick-image.html)
and [Qt scene graph logging](https://doc.qt.io/qt-6/qtquick-visualcanvas-scenegraph.html#logging-support).

#### Graphical trace

Close the existing Workbench window and run this from the checkout with a
temporary course copy. Keep the same cache directory for a disk-warm restart
and repeat without closing the window for a memory-warm trial.

```sh
trace_dir=$(mktemp -d)
trace_overview() {
  XDG_CACHE_HOME="$trace_dir/cache" XDG_STATE_HOME="$trace_dir/state" QWB_THUMB_TRACE=1 \
    NO_COLOR=1 QT_MESSAGE_PATTERN='%{time yyyy-MM-dd hh:mm:ss.zzz} %{threadid} %{category}: %{message}' \
    QT_LOGGING_RULES='qt.scenegraph.general=true;qt.scenegraph.time.texture=true;qt.scenegraph.time.renderloop=true;qt.scenegraph.time.renderer=true' \
    ./bin/quarto-workbench "${temporary_course:?set a temporary course copy}" 2>&1 | tee "$trace_dir/$1.log"
}
trace_overview cold
```

Open Timeline and immediately zoom through the picture threshold in both
directions. Pause three seconds, repeat in the same window and note the
approximate time and position of any stall. Close the window and run
`trace_overview disk` from the same shell for the disk-warm repeat.
Share the logs. The application-only trace uses `QWB_THUMB_TRACE=1`
with the Qt logging rules omitted if logging volume changes the symptom.

The GUI heartbeat is primed while Timeline is visible. Wheel entry,
geometry after the zoom, and the next GUI-delivered swap are recorded
along with thumbnail admissions, capture completions and preview priority
and completion. Geometry timings include synchronous work in the handler.
Qt categories report scene graph synchronization, rendering and texture
uploads where the renderer exposes them. The thread ID helps correlate Qt
events with the GUI logs. A QML profiler capture is needed to attribute
deferred work to individual bindings. Swap delivery measures Qt events.
Physical presentation and time spent before the input reached Qt are
outside this trace.

#### O.12a extended-session check

Eight 17-second passes on the same Big Data copy repeated horizontal jumps,
Ctrl+wheel bursts and Slides/Time switches in one Workbench session. The
three-second intervals allowed thumbnail work to continue. Samples group
the Chromium process family by role and do not track individual process
identities. End-of-pass Chromium PSS was 502, 820, 1,027, 478, 522, 508, 343 and
361 MiB. Window PSS stayed at 163–172 MiB, and backend PSS at 23–24 MiB.
Chromium settled at 13 processes after the first pass. The last two samples
were below the initial sample. A fixed plateau was not established.
An offscreen run cannot attribute memory to desktop textures.

The worker uses a single DevTools capture target, navigating it between
decks. Chromium may retain renderer processes and decoded media after a
navigation. PSS does not distinguish those from caches or allocator
retention. The observed drop shows that the original cold-to-warm increase
was not sufficient evidence for sustained growth. Project reset now
navigates the capture page to blank and browser shutdown closes its pipes.
There is no periodic restart. A browser allocation breakdown and longer
desktop measurement remain open.

### What a change needs

While working, run the most targeted checks for the files touched. Before
closing, run the checks in the last column for each applicable row.

| Changed | While working | Before closing |
|---|---|---|
| `src/workbench/backend/*.py` | `test_workbench.py`, `--only` | `test_workbench.py`, full |
| rest of `src/workbench/` (QML, JS, snippets) | `--only` | full |
| `src/ui/`, `src/platform/` | `--only` | full; `tests/files`; `test_workbench.py` |
| `src/assistant/` | `tests/assistant` | `tests/assistant`, including `test_context.mjs`, and `--only main,signin` |
| `src/files/` | `tests/files` | `tests/files`, `--only picker,resources` |
| `src/terminal/` | `test_terminal.py`, `--only main,signin` | `test_terminal.py`, full; `tests/distribution/install.sh` |
| `plugins/`, `install`, `bin/`, `distribution/` | `tests/distribution/install.sh` | `tests/distribution/install.sh`, full with the new build |
| Document writes, file operations or recovery | `tests/preservation` | `tests/preservation` and desktop recovery when the window is affected |
| `tests/integration/workbench/` | the scenarios touched | full |
| Project model, rendering or Overview | | also `--project` |
| Documentation only | none | none |

### Screenshots

Assertions first. A successful run takes no screenshot. Give a directory to
`run.py` (with `--only` for one scenario) to look at something visual; after a
failure, open its screenshot only when the traceback and log do not explain it.

### Writing a scenario

- Wait for a condition: `session.wait`, `session.until`, `session.accepted` for a
  menu entry, `session.persisted` before a restart, `session.settle` or
  `session.stable` for what is only laid out at the next frame.
- `session.quiet` is for what must *not* happen, or for a delay of the application
  itself. Say which, as everywhere it is used.
- History merges what is typed at one place within 3 s. A step that must be
  undone on its own has to wait that long: fast runs no longer do so by accident.
- A deck that is not `format: revealjs` never starts Reveal: its render fails
  after 15 s. Give fixtures the format unless that is the point.

`run.py` also exercises the folder picker next to the explorer of the bar,
started in a separate process: navigation, filter, separate selection and
scrolling, `Cancel`, `Esc`, `Open`, and `files.json` unchanged by the picker.

To be checked in a session: the picker and the Files panel of the bar open at the
same time, taking and returning the keyboard.

`test_workbench.py` covers QMD analysis, structural operations, files, write conflicts,
alignment with the deck and syntax tokens (with `q2 lsp` if installed). With
`--plugins`, `run.py` also checks the colours painted in the editor during
errors, insertions and deletions, the colour squares and the folding of
structures. `run.py` runs the offscreen window with real `q2` and Chromium on a
synthetic course: thumbnails, saving, undo, moves (keyboard, simulated mouse,
between documents with an image), completion, writing room under the slides (file
unchanged without typing), resources, assistant proposal, external change,
compilation error and session restoration. The bar under the slide (states,
navigation, narrow width), the layout (initial proportions, controls under the
image, memorisation), the dock and the columns (folding, maximising, splitters,
and in Resources, splitter, PNG, SVG, GIF, PDF and CSV previews, drag to the
editor, menu, renaming and trash) are also driven by the mouse (splitters,
headers, tabs, `+` menu, closing), with two real shells if `--plugins` contains
`QMLTermWidget`, a path given by `quickshell_plugin_imports`. Typing in the
renaming field does not reach an offscreen window: it is not covered.

On copies of the Big Data courses: slide/deck matching of CM1, random moves over
five lectures, image transfer between CM1 and CM2, 80 transfers between lectures
undone then redone identically, no refused deletion on their 374 slides. These
measurements date from 24 December 2026.

Highlighting (24 December 2026), read only on the five Big Data courses: the 374
slides analysed one by one, valid positions, 15 to 21 ms median (26 ms at most).
In the offscreen window, on a copy of CM3 (1,126 lines): Python block in partial
selection, unclosed delimiters, lines inserted and deleted during the error, with
no colour lost. In a table or a quote, Q2 reports the error at the end of the
block: at worst one line temporarily stays without colour.

### Historical extraction qualification (24 December 2026)

These results describe the original installer. For the current setup, see
[Installation](#installation).

On a clone, in a Bubblewrap sandbox where all of `/home` is masked (neither the
dotfiles nor their caches), with an empty `HOME` and `q2` absent from the `PATH`:

- `./install`: download and check of `q2`, compilation and loading of the two
  plugins;
- 68 pure tests, 51 assistant tests (1 skipped: XLS workbook not provided), 64
  file tests, assistant context;
- complete interface scenario with the plugins (colours, folding, two shells);
- launcher: migrated state reopened and rendered, double launch refused, stale
  plugin reported;
- Installer checks at that revision: rerun without effect, migration without loss
  or overwrite, failing compilation, foreign file, missing packages (simulated).

Captures compared with those of the source commit: identical apart from random
temporary names and a temporary banner, emitted by both versions at the same
moment of the scenario. The reference itself is only green with a plugin
recompiled from that commit.

Deliberate differences from the source: paths specific to the application;
launcher that reports stale plugins; isolated spreadsheet reader repaired. The
tests of the bar alone (Agenda import, Knowledge, Proton Drive) were not taken
over.

The system and its packages were those of the machine: a fresh Arch installation
was not tried. The real courses were not replayed.

### Checks in a graphical session

- Real mouse, keyboard and touchpad under Hyprland, tiling, resizing, drag and
  drop from a file manager.
- Responsiveness on the real screen: whole file, sustained typing, scrolling.
- Appearance compared with the former Workbench, 20/43/37 layout.
- Typing in the terminals and in the name of a tab.
- Assistant login and one real question to each.
- Eyedropper, **Present**, **Open in terminal**.

## Publishing a release

Machines only consume the latest stable GitHub release (neither draft nor
prerelease): pushing to `main` distributes nothing. An authenticated `gh` is
required on the publishing machine.

```sh
git push origin main
distribution/scripts/release.sh vX.Y.Z                      # notes generated by GitHub
distribution/scripts/release.sh vX.Y.Z --notes "Summary."   # or --notes-file FILE
```

The script requires a clean `main` identical to `origin/main`, refuses a tag
already placed elsewhere, runs `tests/distribution/install.sh`, builds
`dist/quarto-workbench.tar.gz` from that commit then creates the release and its
tag. To fix a published release, publish a higher version without moving the tag.

The archive extracts to `quarto-workbench/` and includes the installer, package
list, terminal presentation code, launcher assets, application and native plugin
sources. It supports `./install` and `./install --check` without Git metadata.

To qualify a specific archive and an upgrade from an extracted older release,
run `tests/distribution/install.sh` with `QWB_TEST_ARCHIVE` set to the tarball and
`QWB_TEST_LEGACY` set to the older release directory. Use
`QWB_TEST_DOWNLOADS` to provide an offline copy of the pinned terminal source.
