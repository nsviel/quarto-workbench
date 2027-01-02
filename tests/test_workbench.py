"""Quarto Workbench: structure parsing, exact-source edits, guarded writes and resources.

Pure tests, no Chromium; those of the syntax tokens also ask `q2 lsp` when q2 is installed. tests/integration/workbench/run.py drives the whole application.
"""

from pathlib import Path
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src/workbench/backend"))

import backend  # noqa: E402
import project  # noqa: E402
import qmd
import selection  # noqa: E402
import render  # noqa: E402
import resources  # noqa: E402
import syntax  # noqa: E402
import watch  # noqa: E402

DECK = """---
pagetitle: Deck
format: revealjs
---

## Title slide


<!-- BLOC: First -->

## Alpha {.center}

```python
## not a heading
<!-- /BLOC -->
```

::: {.columns}
## inside a div
:::


---

[no heading]{.big}


<!-- BLOC: Nested -->

## Beta {#beta}

text


<!-- /BLOC -->

<!-- /BLOC -->

<!-- note about quizzes -->
## Question?

::: {.quiz}

- [yes]{.correct}

::: {.answer}

## Not a slide

:::

:::

## [[Span]{.green} title]{.bold} {image=pic.svg .slide_white}
"""


def titles(document):
    return [slide.title for slide in document.slides()]


def shape(node):
    if node.kind == "slide":
        return node.title
    return {node.title or node.kind: [shape(child) for child in node.children]}


def block(document, name):
    return next(node.id for node in document.root.walk() if node.kind == "block" and node.title == name)


def slide(document, title):
    return next(node.id for node in document.slides() if node.title == title)


def section(document, title):
    return next(node.id for node in document.root.walk() if node.kind == "section" and node.title == title)


class Parsing(unittest.TestCase):
    def test_slides_blocks_and_course_constructions(self):
        document = qmd.parse(DECK)
        self.assertEqual(shape(document.root), {"document": [
            "Title slide",
            {"First": ["Alpha", "", {"Nested": ["Beta"]}]},
            "Question?", "Span title"]})
        self.assertEqual([node.marker for node in document.slides()],
                         ["heading", "heading", "rule", "heading", "heading", "heading"])
        self.assertEqual([node.quiz for node in document.slides()], [False, False, False, False, True, False])

    def test_every_line_belongs_to_at_most_one_slide(self):
        document = qmd.parse(DECK)
        spans = [(node.start, node.end) for node in document.slides()]
        for (_, end), (start, _) in zip(spans, spans[1:]):
            self.assertLessEqual(end, start)

    def test_document_without_markers(self):
        document = qmd.parse("intro\n\n# Part\n\n## A\n\n***\n\nb\n# Other\n\n## C\n")
        self.assertEqual(shape(document.root),
                         {"document": ["", {"Part": ["Part", "A", ""]}, {"Other": ["Other", "C"]}]})

    def test_slide_level_and_hidden_slides(self):
        document = qmd.parse('---\nslide-level: 3\n---\n\n## S\n\n### A {visibility="hidden"}\n')
        self.assertEqual(document.slide_level, 3)
        self.assertEqual([node.hidden for node in document.slides()], [False, True])

    def test_indented_headings_start_slides_outside_lists(self):
        text = ("## A\n\ntext\n\n ## B\n\n   ## C\n\n- item\n\n  ## In a list\n\nafter\n\n"
                "  <!-- title: named -->\n  ## {.center}\n")
        slides = qmd.parse(text).slides()
        self.assertEqual([slide.title for slide in slides], ["A", "B", "C", ""])
        self.assertEqual(slides[-1].name, "named")

    def test_unbalanced_markers_are_tolerated(self):
        document = qmd.parse("## A\n\n<!-- /BLOC -->\n\n<!-- BLOCK: Open -->\n\n## B\n")
        self.assertEqual(shape(document.root), {"document": ["A", {"Open": ["B"]}]})


class Editing(unittest.TestCase):
    def assert_same_slides(self, before, after):
        self.assertEqual(qmd.fingerprints(qmd.parse(before)), qmd.fingerprints(qmd.parse(after)))

    def test_move_keeps_source_and_markers(self):
        document = qmd.parse(DECK)
        text, selection = qmd.move(document, [block(document, "Nested")], slide(document, "Title slide"), "after")
        moved = qmd.parse(text)
        self.assertEqual(titles(moved)[:3], ["Title slide", "Beta", "Alpha"])
        self.assertIn("<!-- BLOC: Nested -->\n\n## Beta {#beta}\n\ntext\n", text)
        self.assertEqual(selection, [block(moved, "Nested")])
        self.assert_same_slides(DECK, text)

    def test_slide_without_heading_stays_a_slide_when_moved(self):
        document = qmd.parse("## A\n\n---\n\nbare\n\n## B\n")
        bare = document.slides()[1].id
        text, _ = qmd.move(document, [bare], slide(document, "B"), "after")
        self.assertEqual(titles(qmd.parse(text)), ["A", "B", ""])
        preamble = qmd.parse("## Top\n\n<!-- BLOC: x -->\n\nbare\n\n<!-- /BLOC -->\n\n## B\n")
        text, _ = qmd.move(preamble, [block(preamble, "x")], slide(preamble, "B"), "after")
        self.assertEqual(len(qmd.parse(text).slides()), 3)

    def test_random_moves_never_change_slide_contents(self):
        random.seed(7)
        document = qmd.parse(DECK)
        identifiers = [node.id for node in document.root.walk() if node.kind != "document"]
        for _ in range(400):
            source, target = random.choice(identifiers), random.choice(identifiers)
            try:
                text, _selection = qmd.move(document, [source], target, random.choice(["before", "after"]))
            except qmd.EditError:
                continue
            self.assert_same_slides(DECK, text)

    def test_branch_cannot_contain_itself(self):
        document = qmd.parse(DECK)
        with self.assertRaises(qmd.EditError):
            qmd.move(document, [block(document, "First")], block(document, "Nested"), "inside")

    def test_comment_is_never_generated_before_the_first_slide(self):
        document = qmd.parse(DECK)
        with self.assertRaisesRegex(qmd.EditError, "empty slide"):
            qmd.group(document, [slide(document, "Title slide")], "Start")
        with self.assertRaisesRegex(qmd.EditError, "empty slide"):
            qmd.move(document, [block(document, "First")], slide(document, "Title slide"), "before")

    def test_hide_and_show_slides(self):
        source = ("---\ntitle: T\nformat: revealjs\n---\n\n## A\n\na\n\n<!-- above B -->\n## B\n\n"
                  "<!-- note -->\n```{.mermaid}\nx --> y\n```\n\n## C\n\nc\n\n## Q\n\n::: {.quiz}\n- a\n:::\n")
        document = qmd.parse(source)
        ids = [slide(document, "B"), slide(document, "C"), slide(document, "Q")]
        text, selection = qmd.toggle_hidden(document, ids)
        hidden = qmd.parse(text)
        self.assertEqual(selection, ids)
        self.assertEqual([(s.title, s.hidden) for s in hidden.slides()],
                         [("A", False), ("B", True), ("C", True), ("Q", True)])
        self.assertIn("<!-- above B -->\n<!--\n## B\n\n<!~~ note ~~>\n```{.mermaid}\nx ~~> y\n```\n-->\n", text)
        self.assertEqual(qmd.toggle_hidden(hidden, ids)[0], source)
        # A mixed selection hides what is still shown, without commenting twice.
        half = qmd.parse(qmd.toggle_hidden(document, ids[:1])[0])
        self.assertEqual(qmd.toggle_hidden(half, ids)[0], text)
        # Commented by hand counts too; a comment inside a slide does not.
        self.assertIsNotNone(qmd.parse("## A\n\n<!--\n## Old\n-->\n\n## C\n").slides()[1].opening)
        self.assertEqual(len(qmd.parse("## A\n\n<!--\n## Old\n-->\nstill A\n").slides()), 1)
        with self.assertRaisesRegex(qmd.EditError, "empty slide"):
            qmd.toggle_hidden(document, [slide(document, "A")])

    def test_hiding_keeps_the_level_of_a_section(self):
        source = "## Top\n\n# One\n\n## a\n\n# Two\n\n## b\n\n## c\n"
        document = qmd.parse(source)
        two = section(document, "Two")
        text, selection = qmd.toggle_hidden(document, [two])
        hidden = qmd.parse(text)
        # Commented out as a whole, it is still a section, at its level and under its id.
        self.assertEqual(shape(hidden.root), shape(document.root))
        self.assertEqual(selection, [two])
        self.assertTrue(all(node.opening is not None for node in hidden.nodes()[two].children))
        self.assertEqual(qmd.toggle_hidden(hidden, [two])[0], source)
        # The title alone would hand its slides to the section before; so would showing one of them.
        with self.assertRaisesRegex(qmd.EditError, "whole section"):
            qmd.toggle_hidden(document, [slide(document, "Two")])
        with self.assertRaisesRegex(qmd.EditError, "whole section"):
            qmd.toggle_hidden(hidden, [slide(hidden, "b")])
        # A title with nothing under it can go alone.
        empty = qmd.parse("# One\n\n## a\n\n# Two\n\n# Three\n")
        self.assertIsNotNone(section(qmd.parse(qmd.toggle_hidden(empty, [slide(empty, "Two")])[0]), "Two"))
        # Commented by hand above shown slides, a title is no section: the deck has none there.
        by_hand = qmd.parse("# One\n\n## a\n\n<!--\n# Two\n-->\n\n## b\n")
        self.assertEqual(shape(by_hand.root), {"document": [{"One": ["One", "a", "Two", "b"]}]})

    def test_hidden_attribute_of_a_section_title_hides_the_section(self):
        document = qmd.parse('# A {visibility="hidden"}\n\n## a\n\n# B\n\n## b\n')
        self.assertEqual([node.hidden for node in document.slides()], [True, True, False, False])

    def test_expand_selection_levels(self):
        source = ("## Intro\n\n<!-- BLOC: B -->\n\n## T\n\nDu **gras [lien](u.html)** é😀 [mot]{.green}.\nSuite.\n\n"
                  "::::: {.columns}\n:::: {.column}\n- un deux\n  suite\n- trois\n::::\n:::::\n\n"
                  "```python\ny = f(\"a b\", (1, 2))\n```\n\n<!-- /BLOC -->\n")
        document = qmd.parse(source)

        def chain(line, needle, tokens=()):
            raw = document.lines[line]
            low = high = [line, selection.units(raw[:raw.index(needle)])]
            found = []
            while (wider := selection.expand(document, 0, tokens, low, high)):
                low, high = wider["from"], wider["to"]
                first, last = document.lines[low[0]], document.lines[high[0]]
                text = "".join(document.lines[low[0]:high[0] + 1])
                text = text[selection.index_of(first, low[1]):len(text) - len(last) + selection.index_of(last, high[1])]
                found.append((text, wider["node"]))
            return found

        paragraph = "Du **gras [lien](u.html)** é😀 [mot]{.green}.\nSuite."
        levels = chain(6, "mot")
        self.assertEqual([text for text, _ in levels[:4]], ["mot", "[mot]", "[mot]{.green}", paragraph])
        self.assertEqual([node for _, node in levels[4:]], ["s2", "b1"])
        self.assertTrue(levels[-1][0].startswith("<!-- BLOC: B -->") and levels[-1][0].endswith("<!-- /BLOC -->"))
        # Q2's punctuation tokens delimit emphasis.
        tokens = [[]] * 6 + [[[2, 3, "qmdPunctuation"], [24, 2, "qmdPunctuation"]]]
        self.assertIn("**gras [lien](u.html)**", [text for text, _ in chain(6, "lien", tokens)])
        self.assertEqual([text for text, _ in chain(11, "deux")[:5]],
                         ["deux", "- un deux\n  suite", "- un deux\n  suite\n- trois",
                          ":::: {.column}\n- un deux\n  suite\n- trois\n::::",
                          "::::: {.columns}\n:::: {.column}\n- un deux\n  suite\n- trois\n::::\n:::::"])
        self.assertEqual([text for text, _ in chain(18, "2)")[:6]],
                         ["2", "1, 2", "(1, 2)", "\"a b\", (1, 2)", "(\"a b\", (1, 2))", "y = f(\"a b\", (1, 2))"])

    def test_structures_of_the_shown_lines(self):
        source = ("## A\n\ntext\nmore\n\n<!-- one line -->\n::: {.fragment}\ninside\n:::\n\n"
                  "```{python}\nx = 1\n```\n\n## B\n")
        document = qmd.parse(source)
        found = selection.structures(document, 0, 13)
        self.assertEqual([(s["first"], s["last"], s["label"], s["node"]) for s in found],
                         [(0, 12, "slide", "s1"), (2, 3, "paragraph", ""), (6, 8, "fragment", ""),
                          (7, 7, "paragraph", ""), (10, 12, "code · python", ""), (11, 11, "paragraph", "")])
        # Only what is wholly shown, and the same ranges as the keyboard selects.
        self.assertEqual([s["label"] for s in selection.structures(document, 6, 3)], ["fragment", "paragraph"])
        grown = selection.expand(document, 0, [], [7, 0], [7, 6])
        self.assertEqual((grown["from"][0], grown["to"][0]), (6, 8))

    def test_group_rename_ungroup(self):
        document = qmd.parse("## T\n\n## A\n\n## B\n\n## C\n")
        text, selection = qmd.group(document, [slide(document, "A"), slide(document, "B")], "Pair")
        grouped = qmd.parse(text)
        self.assertEqual(shape(grouped.root), {"document": ["T", {"Pair": ["A", "B"]}, "C"]})
        renamed, _ = qmd.rename(grouped, selection[0], "Couple")
        self.assertIn("<!-- BLOC -->\n<!-- title: Couple -->\n", renamed)
        flat, _ = qmd.ungroup(qmd.parse(renamed), selection[0])
        self.assertNotIn("BLOC", flat)
        self.assert_same_slides(document.text, flat)
        with self.assertRaises(qmd.EditError):
            qmd.group(document, [slide(document, "A"), slide(document, "C")], "Gap")
        with self.assertRaises(qmd.EditError):
            qmd.group(document, [slide(document, "A")], "bad --> name")

    def test_duplicate_gets_new_identifiers_and_delete_removes(self):
        document = qmd.parse(DECK)
        text, selection = qmd.duplicate(document, [slide(document, "Beta")])
        self.assertIn("## Beta {#beta-2}", text)
        self.assertEqual(titles(qmd.parse(text)).count("Beta"), 2)
        self.assertEqual(len(selection), 1)
        text, _ = qmd.delete(document, [block(document, "First")])
        self.assertEqual(titles(qmd.parse(text)), ["Title slide", "Question?", "Span title"])

    def test_slide_rename_writes_a_title_comment_and_keeps_the_heading(self):
        document = qmd.parse(DECK)
        text, _ = qmd.rename(document, slide(document, "Alpha"), "Editorial")
        self.assertIn("## Alpha {.center}\n<!-- title: Editorial -->\n", text)
        document = qmd.parse(text)
        node = document.nodes()[slide(document, "Alpha")]
        self.assertEqual((node.title, node.name), ("Alpha", "Editorial"))
        text, _ = qmd.rename(document, node.id, "Again")
        self.assertEqual(text.count("<!-- title:"), 1)
        self.assertIn("<!-- title: Again -->", text)
        self.assertEqual(qmd.rename(qmd.parse(text), node.id, "")[0], DECK)
        with self.assertRaises(qmd.EditError):
            qmd.rename(document, node.id, "bad --> title")

    def test_title_comment_places_and_structural_edits(self):
        def names(text):
            return [node.name for node in qmd.parse(text).slides()]

        source = ("## A\n<!-- title: one -->\n\na\n\n---\n\nruled\n\n<!-- title: above -->\n## C\n\nc\n\n"
                  "## D\n\n```\n<!-- title: code -->\n```\n\ntext\n<!-- title: late -->\n")
        self.assertEqual(names(source), ["one", "", "above", ""])
        document = qmd.parse(source)
        ruled = document.slides()[1].id
        text, _ = qmd.rename(document, ruled, "two")
        self.assertIn("---\n\n<!-- title: two -->\n\nruled", text)
        self.assertEqual(names(text), ["one", "two", "above", ""])
        document = qmd.parse(text)
        first, second = [node.id for node in document.slides()[:2]]
        self.assertEqual(names(qmd.move(document, [first], document.slides()[2].id, "after")[0]),
                         ["two", "above", "one", ""])
        self.assertEqual(names(qmd.duplicate(document, [second])[0]), ["one", "two", "two", "above", ""])
        self.assertEqual(names(qmd.delete(document, [first])[0]), ["two", "above", ""])
        # Commented out, a slide keeps its title, which can still change.
        document = qmd.parse("## Z\n\nz\n\n## A\n<!-- title: one -->\n\na\n")
        hidden = qmd.parse(qmd.toggle_hidden(document, [document.slides()[1].id])[0])
        self.assertEqual(hidden.slides()[1].name, "one")
        renamed = qmd.parse(qmd.rename(hidden, hidden.slides()[1].id, "uno")[0])
        self.assertIn("<!~~ title: uno ~~>", renamed.text)
        self.assertIn("## A\n<!-- title: uno -->", qmd.toggle_hidden(renamed, [renamed.slides()[1].id])[0])

    def test_a_hidden_slide_is_renamed_where_its_title_comment_is(self):
        source = "## A\n\na\n\n<!-- title: old -->\n## B\n\nb\n\n## C\n\nc\n"
        below = source.replace("<!-- title: old -->\n## B\n", "## B\n<!-- title: old -->\n")
        # Written above the heading, the comment stays outside the wrapper; below it, goes inside.
        for text, written in ((source, "<!-- title: new -->\n<!--\n## B"), (below, "## B\n<!~~ title: new ~~>")):
            document = qmd.parse(text)
            hidden = qmd.parse(qmd.toggle_hidden(document, [document.slides()[1].id])[0])
            renamed = qmd.parse(qmd.rename(hidden, hidden.slides()[1].id, "new")[0])
            self.assertIn(written, renamed.text)
            self.assertEqual([(s.name, s.hidden) for s in renamed.slides()],
                             [("", False), ("new", True), ("", False)])
            emptied = qmd.parse(qmd.rename(renamed, renamed.slides()[1].id, "")[0])
            self.assertNotIn("title:", emptied.text)
            self.assertEqual([s.hidden for s in emptied.slides()], [False, True, False])

    def test_title_comment_of_a_first_slide_without_heading(self):
        document = qmd.parse("---\nformat: revealjs\n---\n\ntext\n\n## B\n")
        text, _ = qmd.rename(document, document.slides()[0].id, "Intro")
        self.assertIn("---\n\n<!-- title: Intro -->\n\ntext", text)
        self.assertEqual(qmd.parse(text).slides()[0].name, "Intro")
        self.assertFalse(qmd.leading_comment(qmd.parse(text)))
        self.assertTrue(qmd.leading_comment(qmd.parse("<!-- title: x -->\n## A\n")))

    def test_new_slide_has_an_empty_title_comment(self):
        document = qmd.parse("## A\n\na\n")
        text, _ = qmd.new_slide(document, document.slides()[0].id, "New")
        self.assertIn("## New\n<!-- title: -->\n", text)
        self.assertEqual([node.name for node in qmd.parse(text).slides()], ["", ""])

    def test_crlf_and_missing_final_newline_survive(self):
        source = "## T\r\n\r\n## A\r\n\r\ntext\r\n\r\n## B\r\nlast"
        document = qmd.parse(source)
        text, _ = qmd.move(document, [slide(document, "B")], slide(document, "A"), "before")
        self.assertNotIn("\n", text.replace("\r\n", ""))
        self.assertIn("## B\r\nlast\r\n\r\n## A", text)


def events_of(events, wanted):
    return [values for kind, values in events if kind == wanted]


STRUCTURED = """---
title: Deck
format: revealjs
---

## intro {#intro}

<!-- kept with Part one -->
# Part one

## Alpha

{{< meta title >}} and [a link](#intro)

## Beta {#beta}

![](content/image/pixel.png)

::: {.columns}
::: {.column}
nested
:::
:::

<!-- BLOC: Wrap -->

# Part two

## Question

::: {.quiz}
choices

::: {.answer}
yes
:::
:::

## Delta

<!-- /BLOC -->

# Part three

## Epsilon
"""


class Structural(unittest.TestCase):
    """Sections, pastes and multiple selections: nothing lost, nothing else touched."""

    def setUp(self):
        self.document = qmd.parse(STRUCTURED)

    def named(self, kind, title, document=None):
        return next(node.id for node in (document or self.document).root.walk()
                    if node.kind == kind and node.title == title)

    def paragraphs(self, text):
        return sorted(line for line in text.splitlines() if line.strip())

    def test_every_node_has_an_id_of_its_own(self):
        identifiers = [node.id for node in self.document.root.walk()]
        self.assertEqual(len(identifiers), len(set(identifiers)))
        # The first slide and the first section once shared one: deleting the slide took the section.
        text, _ = qmd.delete(self.document, [self.named("slide", "intro")])
        self.assertEqual(text, STRUCTURED.replace("## intro {#intro}\n\n", ""))

    def test_sections_move_whole_and_back_to_the_same_bytes(self):
        one, three = self.named("section", "Part one"), self.named("section", "Part three")
        text, (moved,) = qmd.move(self.document, [one], three, "after")
        result = qmd.parse(text)
        self.assertEqual(self.paragraphs(text), self.paragraphs(STRUCTURED))
        self.assertEqual(shape(result.nodes()[moved]), shape(self.document.nodes()[one]))
        self.assertEqual(text[:text.index("## intro")], STRUCTURED[:STRUCTURED.index("## intro")])
        back, _ = qmd.move(result, [moved], self.named("block", "Wrap", result), "before")
        self.assertEqual(back, STRUCTURED)

    def test_a_drop_that_would_change_the_section_of_other_slides_is_refused(self):
        three, two = self.named("section", "Part three"), self.named("section", "Part two")
        for target, where in ((self.named("slide", "Beta"), "before"), (self.named("slide", "intro"), "before"),
                              (self.named("slide", "Delta"), "before")):
            with self.assertRaisesRegex(qmd.EditError, "change section"):
                qmd.move(self.document, [three], target, where)
        with self.assertRaisesRegex(qmd.EditError, "change section"):
            qmd.move(self.document, [self.named("block", "Wrap")], self.named("slide", "Beta"), "before")
        with self.assertRaisesRegex(qmd.EditError, "into itself"):
            qmd.move(self.document, [two], self.named("slide", "Delta"), "after")

    def test_paste_renames_identifiers_and_can_be_repeated(self):
        items = qmd.clip(self.document, [self.named("section", "Part one")])
        text, (first,) = qmd.paste(self.document, items, "doc", "after")
        self.assertTrue(text.startswith(STRUCTURED))
        self.assertIn("## Beta {#beta-2}", text)
        again, _ = qmd.paste(qmd.parse(text), items, "doc", "after")
        self.assertIn("## Beta {#beta-3}", again)
        self.assertEqual(qmd.parse(text).nodes()[first].title, "Part one")
        # A copy inside a block, of elements of several kinds.
        items = qmd.clip(self.document, [self.named("slide", "intro"), self.named("block", "Wrap")])
        text, selected = qmd.paste(self.document, items, self.named("block", "Wrap"), "after")
        self.assertEqual([identifier[0] for identifier in selected], ["s", "b"])
        self.assertEqual(len(qmd.parse(text).slides()), len(self.document.slides()) + 4)

    def test_a_cut_is_found_again_by_its_source(self):
        items = qmd.clip(self.document, [self.named("slide", "Epsilon")])
        # A slide added above renumbers every node.
        text = STRUCTURED.replace("## intro", "## new\n\n## intro")
        moved = qmd.parse(text)
        self.assertEqual(moved.nodes()[qmd.locate(moved, items)[0]].title, "Epsilon")
        with self.assertRaisesRegex(qmd.EditError, "cut it again"):
            qmd.locate(qmd.parse(text.replace("## Epsilon", "## Epsilon\n\nedited")), items)

    def test_line_endings_and_a_missing_final_newline_survive_a_paste(self):
        source = "## A\r\n\r\na\r\n\r\n## B\r\n\r\nb"
        document = qmd.parse(source)
        items = qmd.clip(document, [document.slides()[0].id])
        text, _ = qmd.paste(document, items, "doc", "after")
        self.assertEqual(text, "## A\r\n\r\na\r\n\r\n## B\r\n\r\nb\r\n\r\n## A\r\n\r\na\r\n")


class Files(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def lecture(self, name, text, configuration="project:\n  type: default\nformat: revealjs\n"):
        directory = self.root / "CM" / name
        (directory / "content/image").mkdir(parents=True)
        (directory / "_quarto.yml").write_text(configuration)
        (directory / "index.qmd").write_text(text)
        return directory / "index.qmd"

    def test_history_refuses_to_overwrite_outside_changes(self):
        path = str(self.root / "a.qmd")
        Path(path).write_text("one\n")
        history = project.History()
        history.apply({path: ("one\n", "two\n")}, "edit")
        with self.assertRaises(qmd.EditError):
            history.apply({path: ("one\n", "three\n")}, "stale")
        Path(path).write_text("outside\n")
        with self.assertRaises(qmd.EditError):
            history.step()
        self.assertEqual(Path(path).read_text(), "outside\n")
        Path(path).write_text("two\n")
        history.step()
        self.assertEqual(Path(path).read_text(), "one\n")
        history.step(redo=True)
        self.assertEqual(Path(path).read_text(), "two\n")
        self.assertEqual([item.name for item in self.root.iterdir()], ["a.qmd"])

    def test_typing_bursts_share_one_step(self):
        path = str(self.root / "a.qmd")
        Path(path).write_text("a")
        history = project.History()
        history.apply({path: ("a", "ab")}, "typing", merge="x")
        history.apply({path: ("ab", "abc")}, "typing", merge="x")
        history.step()
        self.assertEqual(Path(path).read_text(), "a")

    def test_discovery_and_labels(self):
        self.lecture("CM2", "## a\n")
        self.lecture("CM10", "## a\n")
        (self.root / "archive").mkdir()
        (self.root / "archive/old.qmd").write_text("## old\n")
        labels = [project.label(self.root, path) for path in project.documents(self.root)]
        self.assertEqual(labels, ["CM2", "CM10"])

    def put(self, name, text=""):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def found(self):
        return [path.relative_to(self.root).as_posix()
                for path in project.presentations(project.documents(self.root))]

    def test_only_what_renders_as_slides_on_its_own_is_a_presentation(self):
        self.put("_quarto.yml", "project:\n  type: default\n  render:\n    - 'src/**/*.qmd'\n"
                                "    - \"!src/drafts/\"\nformat:\n  revealjs:\n    width: 800\n")
        self.put("src/CM1/fr.qmd", "---\ntitle: Un\n---\n\n{{< include content/part.qmd >}}\n"
                                   "{{< include /src/shared/root.qmd >}}\n")
        self.put("src/CM1/content/part.qmd", "## included\n")
        self.put("src/shared/root.qmd", "## included from the project\n")
        self.put("src/CM1/both.qmd", "---\nformat:\n  revealjs: default\n  html: default\n---\n")
        self.put("src/CM1/page.qmd", "---\nformat: html\n---\n")
        self.put("src/CM1/later.qmd", "---\nformat: [html, revealjs]\n---\n")
        self.put("src/CM1/_partial.qmd", "## a\n")
        self.put("src/_partials/more.qmd", "## a\n")
        self.put("src/drafts/new.qmd", "---\nformat: revealjs\n---\n")
        self.put("notes.qmd", "---\nformat: revealjs\n---\n")
        self.put("src/notes/_metadata.yml", "format: html\n")
        self.put("src/notes/page.qmd", "## a\n")
        self.put("src/notes/talk.qmd", "---\nformat: clean-revealjs\n---\n")
        self.assertEqual(self.found(), ["src/CM1/both.qmd", "src/CM1/fr.qmd", "src/notes/talk.qmd"])

    def test_the_format_may_come_from_an_extension_or_be_absent(self):
        self.put("Course/_quarto.yml", "project:\n  type: teaching\n")
        self.put("Course/_extensions/teaching/_extension.yml",
                 "contributes:\n  project:\n    project:\n      type: default\n    format:\n"
                 "      revealjs:\n        width: 1920\n")
        self.put("Course/CM1/fr.qmd", "## a\n")
        self.put("lone/plain.qmd", "## a\n")
        self.put("lone/talk.qmd", "---\nformat: revealjs\n---\n")
        self.put("lone/broken.qmd", "---\nformat: [revealjs\n---\n")
        self.assertEqual(self.found(), ["Course/CM1/fr.qmd", "lone/broken.qmd", "lone/talk.qmd"])

    def test_presentations_of_one_context_and_of_separate_ones(self):
        self.put("_quarto.yml", "project:\n  type: default\nformat: revealjs\n")
        self.put("_extensions/own/style.scss", ".shared { color: red; }\n")
        first = self.put("src/CM1/fr.qmd", "---\ntitle: \"Cours un\"\n---\n\n::: {.one}\nx\n:::\n")
        second = self.put("src/CM1/en.qmd", "---\npagetitle: Lecture one\n---\n\n## {{< two >}}\n")
        self.put("src/CM1/content/a.csv", "a\n")
        self.put("src/CM2/fr.qmd", "## a\n")
        self.put("Other/_quarto.yml", "project:\n  type: default\nformat: revealjs\n")
        other = self.put("Other/index.qmd", "## {{< three >}}\n")
        events = []
        with mock.patch.object(backend, "emit", lambda kind, **values: events.append((kind, values))), \
                mock.patch.object(backend, "load_index", return_value={}):
            workbench = backend.Workbench()
            workbench.command_open(str(self.root))
            opened = events_of(events, "course")[0]["documents"]
            self.assertEqual([(item["label"], item["relative"]) for item in opened],
                             [("Other", "Other/index.qmd"), ("src · CM1 · en", "src/CM1/en.qmd"),
                              ("src · CM1 · fr", "src/CM1/fr.qmd"), ("src · CM2 · fr", "src/CM2/fr.qmd")])
            titles_of = {Path(item["doc"]).relative_to(self.root).as_posix(): item["title"]
                         for item in events_of(events, "tree")}
            self.assertEqual(titles_of, {"Other/index.qmd": "", "src/CM1/en.qmd": "Lecture one",
                                         "src/CM1/fr.qmd": "Cours un", "src/CM2/fr.qmd": ""})
            workbench.command_completions(str(first))
            found = events[-1][1]
            self.assertIn("two", found["shortcodes"])       # used in the same context
            self.assertNotIn("three", found["shortcodes"])
            self.assertIn("shared", found["classes"])       # the extensions of the context
            workbench.command_completions(str(other))
            self.assertNotIn("shared", events[-1][1]["classes"])
            workbench.command_resources(str(second))
            self.assertEqual(events[-1][1]["root"], str(second.parent / "content"))
            workbench.command_resources(str(second), wide=True)
            self.assertEqual(events[-1][1]["root"], str(self.root))

    def test_dependencies_within_a_shared_context(self):
        configuration = self.put("_quarto.yml", "resources:\n  - src/CM1/content/a.svg\n")
        source = self.put("src/CM1/fr.qmd", "## {image=content/a.svg}\n")
        self.put("src/CM1/content/a.svg", "<svg/>")
        chunk = "![](content/a.svg)\n"
        beside = resources.Plan(source, self.put("src/CM1/en.qmd"))
        self.assertEqual((beside.rewrite(chunk), beside.copies, beside.declaration()), (chunk, {}, None))
        away = resources.Plan(source, self.put("src/CM2/fr.qmd"))
        self.assertEqual(away.rewrite(chunk), chunk)
        self.assertEqual(list(away.copies), [self.root / "src/CM2/content/a.svg"])
        self.assertEqual(away.declaration(), (str(configuration), ["src/CM2/content/a.svg"]))

    def test_dependencies_are_copied_without_overwriting(self):
        source = self.lecture(
            "CM1", "## T\n\n## {image=scale.svg}\n\n![](content/image/a.png)\n\n![](gone.png)\n",
            "resources:\n  - content/image/scale.svg\n\nformat: revealjs\n")
        destination = self.lecture("CM2", "## D\n", "resources:\n  - content/image/other.svg\n")
        images = source.parent / "content/image"
        (images / "scale.svg").write_text("<svg/>")
        (images / "a.png").write_text("source image")
        (destination.parent / "content/image/a.png").write_text("another image")
        before = qmd.parse(source.read_text())

        def planned(choices=None):
            plan = resources.Plan(source, destination, boundary=self.root, choices=choices)
            _, text, _ = qmd.transfer(before, [before.slides()[1].id], qmd.parse(destination.read_text()),
                                      "doc", "after", plan.rewrite)
            return plan, text

        # A different file of the same name is for the author to settle.
        plan, _ = planned()
        conflict = str(destination.parent / "content/image/a.png")
        self.assertEqual([item["key"] for item in plan.conflicts], [conflict])
        plan, text = planned({conflict: "rename"})
        self.assertIn("{image=scale.svg}", text)
        self.assertIn("![](content/image/a-2.png)", text)
        self.assertEqual(plan.missing, ["gone.png"])
        self.assertEqual(plan.declaration()[1], ["content/image/scale.svg"])
        project.commit({}, plan.copies)
        self.assertEqual((destination.parent / "content/image/a.png").read_text(), "another image")
        self.assertEqual((destination.parent / "content/image/a-2.png").read_text(), "source image")
        plan, text = planned({conflict: "reuse"})
        self.assertIn("![](content/image/a.png)", text)
        self.assertEqual((plan.copies, plan.conflicts), ({}, []))

    def test_resources_are_declared_where_the_destination_lists_them(self):
        self.put("_quarto.yml", "format: revealjs\n")
        self.put("a/_metadata.yml", "resources:\n  - content/v.mp4\n")
        source = self.put("a/index.qmd")
        self.put("a/content/v.mp4", "video")
        metadata = self.put("b/_metadata.yml", "resources:\n  - content/other.png\n")
        plan = resources.Plan(source, self.put("b/index.qmd"), boundary=self.root)
        plan.rewrite("{{< video content/v.mp4 >}}\n")
        self.assertEqual(plan.declaration(), (str(metadata), ["content/v.mp4"]))
        history = project.History(stash=self.root / "stash")
        history.apply({}, "move", copies=plan.copies, declare=plan.declaration())
        self.assertIn("  - content/v.mp4\n", metadata.read_text())
        history.step()
        self.assertIn("  - content/v.mp4\n", metadata.read_text())
        self.assertTrue((self.root / "b/content/v.mp4").exists())
        history.close()

    def test_references_in_code_are_left_alone(self):
        source = self.put("s/a.qmd")
        for name in ("s/a.png", "s/b.png", "s/data.csv"):
            self.put(name, name)
        destination = self.put("d/a.qmd")
        self.put("d/a.png", "taken")
        chunk = ("## A\n\n![](a.png) `![](b.png)`\n\n```markdown\n![](b.png)\n```\n\n"
                 "```{python}\nread(\"data.csv\")\n```\n\n<!--\n## H\n\n![](a.png?v=1)\n-->\n")
        plan = resources.Plan(source, destination, boundary=self.root,
                              choices={str(self.root / "d/a.png"): "rename"})
        self.assertEqual(plan.rewrite(chunk), chunk.replace("![](a.png) ", "![](a-2.png) ")
                         .replace("a.png?v=1", "a-2.png?v=1"))
        self.assertEqual(list(plan.copies), [self.root / "d/a-2.png"])
        self.assertEqual(plan.notes, ["Code reads data.csv, which was not copied."])

    def test_shared_rooted_and_included_resources(self):
        self.put("_quarto.yml", "format: revealjs\n")
        self.put("CM1/content/shared.png", "shared")
        self.put("CM1/content/x.png", "x")
        source = self.put("CM1/fr/index.qmd")
        # Language variants reaching one folder: nothing to copy.
        beside = resources.Plan(source, self.put("CM1/en/index.qmd"))
        self.assertEqual(beside.rewrite("![](../content/x.png)"), "![](../content/x.png)")
        self.assertEqual(beside.copies, {})
        # Elsewhere the same layout is kept; a path from the root of the context still holds.
        away = resources.Plan(source, self.put("CM2/fr/index.qmd"))
        self.assertEqual(away.rewrite("![](../content/x.png) ![](/CM1/content/shared.png)"),
                         "![](../content/x.png) ![](/CM1/content/shared.png)")
        self.assertEqual(list(away.copies), [self.root / "CM2/content/x.png"])
        # An included file brings what it names; a missing one is refused.
        self.put("CM1/fr/_part.qmd", "![](pic.png)\n")
        self.put("CM1/fr/pic.png", "pic")
        plan = resources.Plan(source, self.root / "CM2/fr/index.qmd")
        plan.rewrite("{{< include _part.qmd >}}\n")
        self.assertEqual(sorted(path.name for path in plan.copies), ["_part.qmd", "pic.png"])
        plan.rewrite("{{< include _gone.qmd >}}\n")
        self.assertIn("_gone.qmd", plan.refusals[0])

    def test_incompatible_contexts_are_told(self):
        source = self.put("a/index.qmd")
        self.put("a/_quarto.yml", "format: revealjs\n")
        self.put("a/_extensions/course/_extension.yml", "version: 1.0.0\n")
        destination = self.put("b/index.qmd")
        self.put("b/_quarto.yml", "format: revealjs\n")
        plan = resources.Plan(source, destination, levels=(3, 2), boundary=self.root)
        plan.rewrite("### T\n\n::: {.quiz}\n- a\n:::\n")
        self.assertIn("heading level", plan.refusals[0])
        self.assertEqual(plan.notes, ["The destination lacks the extension(s) course."])

    def test_a_transfer_is_one_transaction(self):
        first = self.put("a/a.qmd", "one\n")
        second = self.put("b/b.qmd", "two\n")
        picture = self.put("a/p.png", "picture")
        configuration = self.put("b/_quarto.yml", "format: revealjs\n")
        copy = self.root / "b/content/p.png"
        history = project.History(stash=self.root / "stash")
        changes = {str(first): ("one\n", "\n"), str(second): ("two\n", "two\n![](content/p.png)\n")}

        def state():
            return first.read_text(), second.read_text(), configuration.read_text(), copy.exists()

        start = state()
        # A write that fails leaves nothing behind, neither text nor file nor folder.
        real = project.write

        def failing(path, text, expected=None, **options):
            if Path(path) == first:
                raise OSError("disk full")
            real(path, text, expected, **options)

        with mock.patch.object(project, "write", failing), self.assertRaises(project.RecoveryRequired):
            history.apply(changes, "move", copies={copy: picture},
                          declare=(str(configuration), ["content/p.png"]))
        self.assertEqual(state(), (*start[:3], True))
        self.assertEqual(copy.read_bytes(), picture.read_bytes())
        # A file that appeared where one was to be created is never overwritten.
        copy.write_text("theirs")
        with self.assertRaises(qmd.EditError):
            history.apply(changes, "move", copies={copy: picture})
        self.assertEqual((copy.read_text(), first.read_text()), ("theirs", "one\n"))
        copy.unlink()
        copy.parent.rmdir()

        history.apply(changes, "move", copies={copy: picture}, declare=(str(configuration), ["content/p.png"]))
        done = state()
        self.assertEqual(copy.read_text(), "picture")
        history.step()
        self.assertEqual(state(), (*start[:2], done[2], True))
        history.step(redo=True)
        self.assertEqual(state(), done)
        # Edited elsewhere since: the other lines of the configuration stay.
        configuration.write_text(done[2] + "lang: fr\n")
        history.step()
        self.assertEqual(configuration.read_text(), done[2] + "lang: fr\n")
        history.step(redo=True)
        self.assertIn("content/p.png", configuration.read_text())
        # A copy changed since, or named by another text, is left where it is.
        copy.write_text("retouched")
        self.assertEqual(history.step()["kept"], [str(copy)])
        self.assertEqual(copy.read_text(), "retouched")
        self.assertIn("content/p.png", configuration.read_text())
        with self.assertRaisesRegex(qmd.EditError, "something else"):
            history.step(redo=True)
        copy.write_text("picture")
        history.step(redo=True)
        self.assertEqual(history.step(used=lambda texts, copies, configuration: {str(copy)})["kept"], [str(copy)])
        history.step(redo=True)
        # A document changed outside: the step is refused as a whole.
        second.write_text("external\n")
        with self.assertRaisesRegex(qmd.EditError, "outside"):
            history.step()
        self.assertTrue(copy.exists())
        self.assertEqual((first.read_text(), second.read_text()), ("\n", "external\n"))
        history.close()

    def test_markup_and_import(self):
        document = self.lecture("CM1", "## a\n")
        image = document.parent / "content/image/my plot.png"
        image.write_text("x")
        self.assertEqual(project.markup(document, image), "![](<content/image/my plot.png>){width=100%}")
        self.assertEqual(project.markup(document, document.parent / "content/v.mp4"),
                         "{{< video content/v.mp4 >}}")
        outside = self.root / "my plot.png"
        outside.write_text("y")
        imported = project.import_files([outside], document.parent / "content/image")
        self.assertEqual(Path(imported[0]).name, "my plot-2.png")
        self.assertEqual(image.read_text(), "x")


DESCRIBED = """---
format: revealjs
---

<!-- BLOC: A -->
## One

x

<!-- /BLOC -->

<!-- BLOC: B -->

text without heading

<!-- /BLOC -->
"""


CANONICAL = """---
format: revealjs
---

<!-- BLOC -->
<!-- title: Introduction -->
<!-- description: Introduce the objectives. -->

<!-- title: First -->
## One

x

<!-- /BLOC -->

<!-- BLOC -->

text without heading

<!-- /BLOC -->
"""


class Blocks(unittest.TestCase):
    def blocks(self, text):
        return [node for node in qmd.parse(text).root.walk() if node.kind == "block"]

    def read(self, text):
        return [(node.title, node.description) for node in self.blocks(text)]

    def test_metadata_is_told_from_slide_titles_by_its_place(self):
        self.assertEqual(self.read(CANONICAL), [("Introduction", "Introduce the objectives."), ("", "")])
        self.assertEqual([slide.name for slide in qmd.parse(CANONICAL).slides()], ["First", ""])
        # Named in the marker, as before: the title comment under it is the slide's.
        older = "<!-- BLOC: Old -->\n<!-- title: Slide -->\n## One\n\n<!-- /BLOC -->\n"
        self.assertEqual(self.read(older), [("Old", "")])
        self.assertEqual(qmd.parse(older).slides()[0].name, "Slide")

    def test_renaming_changes_the_title_alone_and_both_fields_are_optional(self):
        renamed = qmd.rename(qmd.parse(CANONICAL), "b1", "Opening")[0]
        self.assertEqual(renamed, CANONICAL.replace("title: Introduction", "title: Opening"))
        untitled = qmd.rename(qmd.parse(CANONICAL), "b1", "")[0]
        self.assertEqual(untitled, CANONICAL.replace("<!-- title: Introduction -->\n", ""))
        self.assertEqual(qmd.rename(qmd.parse(untitled), "b1", "Introduction")[0], CANONICAL)
        for text in ("short", "why\n\n## not a slide\nthen --> what", "  indented\nsecond"):
            written = qmd.describe(qmd.parse(CANONICAL), "b2", text)[0]
            self.assertEqual(self.read(written)[1], ("", text))
            self.assertEqual(qmd.describe(qmd.parse(written), "b2", "")[0], CANONICAL)

    def test_an_older_block_is_rewritten_only_when_edited(self):
        older = ("---\nformat: revealjs\n---\n\n<!-- BLOCK: A -->\n<!-- title: Slide -->\n## One\n\n"
                 "<!-- /BLOCK -->\n\n<!-- BLOC: B -->\n## Two\n\n<!-- /BLOC -->\n")
        document = qmd.parse(older)
        moved = qmd.move(document, ["b2"], "b1", "before")[0]
        self.assertIn("<!-- BLOCK: A -->", moved)
        self.assertIn("<!-- BLOC: B -->", qmd.toggle_hidden(document, ["b2"])[0])
        renamed = qmd.rename(document, "b1", "New")[0]
        self.assertEqual(renamed, older.replace("<!-- BLOCK: A -->\n", "<!-- BLOCK -->\n<!-- title: New -->\n\n"))
        self.assertEqual(qmd.parse(renamed).slides()[0].name, "Slide")
        described = qmd.describe(document, "b2", "aim")[0]
        self.assertEqual(described, older.replace(
            "<!-- BLOC: B -->\n", "<!-- BLOC -->\n<!-- title: B -->\n<!-- description: aim -->\n"))

    def test_metadata_goes_with_its_block(self):
        document = qmd.parse(CANONICAL)
        wanted = ("Introduction", "Introduce the objectives.")
        hidden = qmd.toggle_hidden(document, ["b1"])[0]
        self.assertEqual(self.read(hidden)[0], wanted)
        self.assertEqual(self.read(qmd.move(document, ["b2"], "b1", "before")[0]), [("", ""), wanted])
        self.assertEqual(self.read(qmd.duplicate(document, ["b1"])[0]), [wanted, wanted, ("", "")])
        other = qmd.parse("---\nformat: revealjs\n---\n\n## Other\n")
        source, destination, _ = qmd.transfer(document, ["b1"], other, "doc", "after")
        self.assertEqual((self.read(source), self.read(destination)), ([("", "")], [wanted]))
        ungrouped = qmd.ungroup(document, "b1")[0]
        self.assertNotIn("Introduc", ungrouped)
        self.assertEqual(qmd.parse(ungrouped).slides()[0].name, "First")

    def test_new_blocks_and_names_beside_a_marker(self):
        plain = qmd.parse("---\nformat: revealjs\n---\n\n## Zero\n\n<!-- title: Kept -->\n## One\n")
        grouped = qmd.group(plain, [plain.slides()[1].id], "Named")[0]
        self.assertIn("<!-- BLOC -->\n<!-- title: Named -->\n\n<!-- title: Kept -->\n", grouped)
        self.assertEqual(self.read(grouped), [("Named", "")])
        # A slide without heading, right under a bare marker, is named without naming the block.
        bare = qmd.parse("---\nformat: revealjs\n---\n\n## Zero\n\n<!-- BLOC -->\ntext\n<!-- /BLOC -->\n")
        if not bare.problem:
            named = qmd.rename(bare, bare.slides()[1].id, "Mine")[0]
            self.assertEqual(self.read(named), [("", "")])
            self.assertEqual(qmd.parse(named).slides()[1].name, "Mine")

    def test_the_project_is_called_as_its_configuration_says(self):
        with tempfile.TemporaryDirectory() as folder:
            configuration = Path(folder) / "_quarto.yml"
            configuration.write_text('project:\n  title: "Big Data"\ntitle: Other\n')
            self.assertEqual(project.declared_title(Path(folder)), "Big Data")
            configuration.write_text("project:\n  type: x\n\ntitle: Root\n")
            self.assertEqual(project.course_title(Path(folder), []), "Root")
            configuration.write_text("project:\n  type: x\n")
            self.assertEqual(project.course_title(Path(folder), []), "")


class Durations(unittest.TestCase):
    def test_block_duration_preserves_the_source(self):
        for marker in ("<!-- BLOC: Lab -->", "<!-- BLOC -->\r\n<!-- title: Lab -->"):
            with self.subTest(marker=marker):
                source = ("## Start\r\n\r\n" + marker + "\r\n<!-- description: Discuss. -->"
                          "\r\n\r\n## First\r\n<!-- duration: 30s -->\r\n\r\nwork"
                          "\r\n\r\n## Second\r\n\r\nmore\r\n\r\n<!-- /BLOC -->")
                written, selection = qmd.set_duration(qmd.parse(source), "b1", "2min")
                self.assertEqual(selection, ["b1"])
                self.assertEqual(written, source.replace("<!-- description: Discuss. -->",
                                 "<!-- description: Discuss. -->\r\n<!-- duration: 2:00 -->"))
                updated, _ = qmd.set_duration(qmd.parse(written), "b1", "90s")
                self.assertEqual(updated, written.replace("duration: 2:00", "duration: 1:30"))
                self.assertEqual(qmd.set_duration(qmd.parse(updated), "b1", "")[0], source)

    def test_duration_values_and_existing_comment_format(self):
        for value, seconds in (("30s", 30), ("10min", 600), ("1h", 3600), ("10", 600)):
            with self.subTest(value=value):
                source = ("<!-- BLOC -->\r\n<!-- title: Lab -->\r\n"
                          f"  <!-- duration :  {value}   --> \r\n"
                          "<!-- description: Discuss. -->\r\n\r\n## First\r\n\r\nWork\r\n"
                          "<!-- /BLOC -->")
                parsed = qmd.parse(source)
                self.assertEqual(parsed.nodes()["b1"].duration, seconds)
                changed, _ = qmd.set_duration(parsed, "b1", "5")
                self.assertEqual(changed, source.replace(f":  {value}   -->", ":  5:00   -->"))

    def test_scopes_and_invalid_values(self):
        text = """---
format: revealjs
duration: "1:30" # target
format-options:
  duration: 7min
---

## Loose

<!-- BLOC -->
<!-- title: Exercise -->
<!-- duration: 1min -->
<!-- description: Discuss the findings. -->

## First

<!-- duration: 15s -->

Text

## Second

<!-- duration: soon -->

## Third

<!-- duration: 7s -->
<!-- duration: 8s -->

<!-- /BLOC -->
"""
        doc = qmd.parse(text)
        tree = qmd.tree(doc)
        block = tree["children"][1]
        self.assertEqual((tree["duration"], block["duration"], block["description"]),
                         (90, 60, "Discuss the findings."))
        self.assertEqual([slide.duration for slide in doc.slides()], [None, 15, None, None])
        self.assertIn("Invalid duration", doc.slides()[2].duration_problem)
        self.assertIn("Multiple duration", doc.slides()[3].duration_problem)
        fixed, _ = qmd.set_duration(doc, "s4", "0:12")
        self.assertEqual(qmd.parse(fixed).slides()[-1].duration, 12)
        removed, _ = qmd.set_duration(qmd.parse(fixed), "s4", "")
        self.assertNotIn("duration: 0:12", removed)
        self.assertIn("duration: soon", removed)
        with self.assertRaisesRegex(qmd.EditError, "non-negative duration"):
            qmd.set_duration(doc, "s2", "-1min")

    def test_serialization_preserves_content_and_line_endings(self):
        text = "## First\r\n\r\nOne\r\n\r\n## Last"
        written, _ = qmd.set_duration(qmd.parse(text), "s2", "2min")
        self.assertEqual(written, text + "\r\n<!-- duration: 2:00 -->")
        self.assertEqual(qmd.set_duration(qmd.parse(written), "s2", "")[0], text)
        implicit = qmd.parse("Opening paragraph\n\n## Next\n")
        timed, _ = qmd.set_duration(implicit, "s1", "10s")
        parsed = qmd.parse(timed)
        self.assertFalse(qmd.leading_comment(parsed))
        self.assertEqual([slide.duration for slide in parsed.slides()], [10, None])

    def test_hidden_and_quiz_metadata_survive_source_edits(self):
        text = ("## Visible\n\nOpening\n\n## Hidden\n<!-- duration: 20s -->\n\nContent\n\n"
                "## Question\n<!-- duration: 1min -->\n\n::: {.quiz}\n\n- Yes\n\n"
                "::: {.answer}\n\nAnswer\n\n:::\n\n:::\n")
        doc = qmd.parse(text)
        hidden, _ = qmd.toggle_hidden(doc, ["s2"])
        parsed = qmd.parse(hidden)
        self.assertTrue(parsed.slides()[1].hidden)
        self.assertEqual(parsed.slides()[1].duration, 20)
        edited, _ = qmd.set_duration(parsed, "s2", "25s")
        self.assertIn("<!~~ duration: 0:25 ~~>", edited)
        shown, _ = qmd.toggle_hidden(qmd.parse(edited), ["s2"])
        self.assertEqual(qmd.parse(shown).slides()[1].duration, 25)
        self.assertTrue(doc.slides()[2].quiz)
        self.assertEqual(doc.slides()[2].duration, 60)
        self.assertEqual(len(doc.slides()[2].parts), 2)

    def test_block_budget_survives_adding_and_removing_a_slide(self):
        source = ("<!-- BLOC: Lab -->\n<!-- duration: 30min -->\n\n"
                  "## Exercise\n\nWork\n\n<!-- /BLOC -->\n")
        added, selection = qmd.new_slide(qmd.parse(source), "b1")
        self.assertIn("<!-- BLOC: Lab -->\n<!-- duration: 30min -->\n", added)
        self.assertEqual(len(qmd.parse(added).slides()), 2)
        removed, _ = qmd.delete(qmd.parse(added), selection)
        self.assertEqual(removed, source)

    def test_moving_and_copying_duration_metadata(self):
        source = qmd.parse("## Start\n\n<!-- BLOC: Lab -->\n<!-- duration: 4min -->\n\n"
                           "## Exercise\n\n<!-- duration: 90s -->\n\nWork\n\n<!-- /BLOC -->\n")
        dest = qmd.parse("## Destination\n\nIntro\n")
        for keep in (False, True):
            for identifier in ("s2", "b1"):
                with self.subTest(keep=keep, identifier=identifier):
                    before, after, _ = qmd.transfer(source, [identifier], dest, "doc", "after", keep=keep)
                    tree = qmd.tree(qmd.parse(after))
                    self.assertEqual(qmd.parse(after).slides()[-1].duration, 90)
                    self.assertEqual(tree["children"][-1]["duration"], 240 if identifier == "b1" else 90)
                    self.assertEqual("duration: 90s" in before, keep)
                    self.assertEqual("duration: 4min" in before, keep or identifier == "s2")


class Thumbnails(unittest.TestCase):
    def test_cache_is_bounded_by_count_and_size(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            for age in range(6):
                image = folder / f"{age}.webp"
                image.write_bytes(b"x" * 100)
                os.utime(image, (1_000_000 - age, 1_000_000 - age))
            left = lambda: sorted(item.stem for item in folder.iterdir())
            backend.prune(folder, keep=4, size=10_000)
            self.assertEqual(left(), ["0", "1", "2", "3"])
            backend.prune(folder, keep=4, size=250)
            self.assertEqual(left(), ["0", "1"])


class Execution(unittest.TestCase):
    """Code cells run for a render asked with execution, once, on the text it was asked for."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        folder = Path(temporary.name)
        self.path = folder / "index.qmd"
        self.path.write_text("## A\n\n```{python}\nprint(1)\n```\n")
        self.events, self.commands = [], []
        for patch in (mock.patch.object(backend, "emit", lambda kind, **values: self.events.append((kind, values))),
                      mock.patch.object(backend, "CACHE", folder / "cache"),
                      mock.patch.object(backend, "STATE", folder / "state"),
                      mock.patch.object(render, "watched", self.q2),
                      mock.patch.object(render.os, "access", return_value=True)):
            patch.start()
            self.addCleanup(patch.stop)
        self.workbench = backend.Workbench()
        self.renderer = self.workbench.renderer
        self.workbench.refresh(self.path)
        deck = mock.Mock(slides=[], keys=mock.Mock(return_value=[]))
        self.renderer.load = lambda page: deck
        self.renderer.capture = mock.Mock()
        self.doc = str(self.path)

    def q2(self, arguments, target, timeout):
        """Stands for q2: notes whether cells were left out, and writes the page."""
        self.commands.append("--no-execute" not in arguments)
        page = target / "index.html"
        page.write_text("page")
        os.utime(page, ns=(len(self.commands), len(self.commands)))
        return subprocess.CompletedProcess(arguments, 0, "", "")

    def ask(self, **values):
        self.workbench.command_render(self.doc, **values)

    def with_execution(self):
        self.ask(execute=True, rev=self.workbench.document(self.doc).revision)

    def run_queued(self):
        """What the worker does with what waits."""
        while job := self.renderer.take("execution") or self.renderer.take("render"):
            self.renderer.render(*job)

    def test_execution_is_asked_once_and_changes_nothing_after(self):
        self.ask()
        self.run_queued()
        self.with_execution()
        self.run_queued()
        self.ask()
        self.run_queued()
        self.renderer.want([(self.doc, [], self.path.read_text())], refresh=True)
        self.renderer.serve(self.renderer.wanted)
        self.assertEqual(self.commands, [False, True, False, False])
        self.assertEqual([values["skippedCode"] for kind, values in self.events
                          if kind == "render" and values["state"] == "ok"], [True, False, True, True])

    def test_renderer_reset_expires_queued_work_and_labels_old_results(self):
        self.renderer.submit("preview", self.doc, "slide", 0, -1)
        self.renderer.request(self.doc, "source")
        self.renderer.reset()
        self.assertIsNone(self.renderer.take("preview"))
        self.assertIsNone(self.renderer.take("render"))
        self.assertFalse(self.renderer.latest)
        self.renderer.publish("preview", doc=self.doc)
        self.assertNotEqual(self.events[-1][1]["generation"], self.renderer.project_generation)

    def test_a_waiting_execution_is_not_lost_to_a_render_of_the_same_text(self):
        self.ask()                  # the render the save just before asked for
        self.with_execution()
        self.ask()
        self.assertIsNotNone(self.renderer.next_execution)
        self.renderer.render(*self.renderer.take("execution"))
        self.assertEqual(self.commands, [True])

    def test_a_change_made_outside_is_never_executed(self):
        self.with_execution()
        self.run_queued()
        self.path.write_text(self.path.read_text() + "\n## Outside\n")
        self.workbench.watch()
        self.run_queued()
        self.assertEqual(self.commands, [True, False])

    def test_a_text_changed_before_its_execution_is_not_executed(self):
        self.with_execution()
        self.path.write_text(self.path.read_text() + "\n## Outside\n")
        self.renderer.render(*self.renderer.take("execution"))
        self.assertEqual(self.commands, [False])
        self.assertIn("notice", [kind for kind, _ in self.events])

    def test_a_revision_the_window_did_not_show_is_refused(self):
        with self.assertRaises(qmd.EditError):
            self.ask(execute=True, rev="stale")
        self.assertIsNone(self.renderer.next_execution)

    def test_present_waits_for_an_execution_asked_first(self):
        shown = []
        self.renderer.show = shown.append
        self.ask()
        self.run_queued()
        self.with_execution()
        self.workbench.command_present(self.doc)
        self.assertEqual(shown, [])
        self.run_queued()
        self.assertEqual((len(shown), self.commands), (1, [False, True]))


    def test_present_opens_a_window_at_the_first_slide_and_runs_no_cell(self):
        started = []
        self.workbench.chromium = lambda url, profile, *options: started.append((url, profile, options))
        self.workbench.command_present(self.doc)
        self.run_queued()
        self.assertNotIn(True, self.commands)
        self.workbench.presentation = None
        page = Path("/deck.html")
        self.workbench.show_presentation(page)
        self.assertEqual(started[-1], (page.as_uri() + "#/", "present", ()))


class Saving(unittest.TestCase):
    """The edit command of the backend: what the editor relies on to lose nothing."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.path = Path(temporary.name) / "index.qmd"
        self.path.write_text("## A\n\none\n\n## B\n\ntwo\n")
        self.events = []
        patches = [mock.patch.object(backend, "emit", lambda kind, **values: self.events.append((kind, values))),
                   mock.patch.object(backend, "STATE", Path(temporary.name) / "state")]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.workbench = backend.Workbench()
        self.workbench.refresh(self.path)

    def edit(self, start, base, text):
        self.workbench.command_edit(str(self.path), start, base, text, token=1)
        return [kind for kind, _ in self.events]

    def test_lines_moved_outside_are_rejected(self):
        self.path.write_text("## New\n\n## A\n\none\n\n## B\n\ntwo\n")
        self.assertIn("conflict", self.edit(4, "## B\n\ntwo\n", "## B\n\nmine\n"))
        self.assertEqual(self.path.read_text(), "## New\n\n## A\n\none\n\n## B\n\ntwo\n")

    def test_a_snippet_is_an_undo_step_of_its_own(self):
        original = self.path.read_text()
        typed, expanded = "## A\n\nfrag\n", "## A\n\n::: {.fragment}\n\n:::\n"
        self.workbench.command_edit(str(self.path), 0, "## A\n\none\n", expanded, token=1, before=typed)
        self.assertEqual([kind for kind, _ in self.events].count("saved"), 1)
        self.assertTrue(self.path.read_text().startswith(expanded))
        # What is typed in the fields afterwards does not merge into the expansion.
        self.edit(0, expanded, expanded.replace("\n\n:::", "\nx\n:::"))
        for text in (expanded, typed):
            self.workbench.command_undo()
            self.assertTrue(self.path.read_text().startswith(text), self.path.read_text())
        self.workbench.command_undo()
        self.assertEqual(self.path.read_text(), original)

    def test_conflict_keeps_the_file_and_saves_a_copy(self):
        self.path.write_text("## A\n\ntheirs\n\n## B\n\ntwo\n")
        kinds = self.edit(0, "## A\n\none\n", "## A\n\nmine\n")
        self.assertIn("conflict", kinds)
        self.assertNotIn("saved", kinds)
        self.assertIn("theirs", self.path.read_text())
        recovery = next(values["recovery"] for kind, values in self.events if kind == "conflict")
        self.assertEqual(Path(recovery).read_text(), "## A\n\nmine\n")

    def test_an_emptied_selection_is_not_written_back_into_a_changed_file(self):
        self.workbench.command_source(str(self.path), 4, 7)
        self.assertIn("saved", self.edit(4, "## B\n\ntwo\n", ""))
        # Nothing is left to find the place by: untouched, the file takes the typing there.
        self.assertIn("saved", self.edit(4, "", "## B2\n"))
        self.assertIn("saved", self.edit(4, "## B2\n", ""))
        self.path.write_text("## New\n\nn\n\n" + self.path.read_text())
        changed = self.path.read_text()
        self.events.clear()
        self.assertIn("conflict", self.edit(4, "", "typed\n"))
        self.assertEqual(self.path.read_text(), changed)


class Clipboard(unittest.TestCase):
    """Cut, copy and paste through the backend: one step each, nothing written before the paste."""

    def setUp(self):
        Saving.setUp(self)
        self.path.write_text(STRUCTURED)
        self.workbench.refresh(self.path)

    def node(self, title, kind="slide"):
        document = self.workbench.document(self.path)
        return next(node.id for node in document.root.walk() if node.kind == kind and node.title == title)

    def op(self, op, **values):
        self.workbench.command_op(op, str(self.path), **values)

    def test_a_cut_writes_nothing_and_its_paste_is_one_step(self):
        self.workbench.command_clip(str(self.path), [self.node("Part one", "section")], cut=True)
        self.assertEqual(self.path.read_text(), STRUCTURED)
        self.op("paste", target="doc")
        self.assertNotEqual(self.path.read_text(), STRUCTURED)
        self.assertIsNone(self.workbench.clipboard)
        with self.assertRaisesRegex(qmd.EditError, "Nothing has been cut"):
            self.op("paste", target="doc")
        self.workbench.command_undo()
        self.assertEqual(self.path.read_text(), STRUCTURED)
        self.assertFalse(self.workbench.history.done)

    def test_a_copy_outlives_its_original(self):
        self.workbench.command_clip(str(self.path), [self.node("Epsilon")])
        self.op("delete", ids=[self.node("Epsilon")])
        self.op("paste", target="doc")
        self.assertIn("## Epsilon", self.path.read_text())

    def elsewhere(self):
        """Another presentation, in a folder of its own, and what the backend then says."""
        other = self.path.parent / "other/index.qmd"
        other.parent.mkdir()
        other.write_text("## Z\n")
        self.workbench.refresh(other)
        said = []
        patcher = mock.patch.object(backend, "emit", lambda kind, **values: said.append((kind, values)))
        patcher.start()
        self.addCleanup(patcher.stop)
        return other, said

    def picture(self):
        picture = self.path.parent / "content/image/pixel.png"
        picture.parent.mkdir(parents=True)
        picture.write_text("picture")
        return picture

    def test_a_copy_pasted_elsewhere_brings_its_resources_once_a_conflict_is_settled(self):
        picture = self.picture()
        other, said = self.elsewhere()
        taken = other.parent / "content/image/pixel.png"
        taken.parent.mkdir(parents=True)
        taken.write_text("another")
        self.workbench.command_clip(str(self.path), [self.node("Beta")])
        said.clear()
        self.workbench.command_op("paste", str(other), target="doc")
        conflicts = next(values for kind, values in said if kind == "conflicts")
        self.assertEqual([item["key"] for item in conflicts["files"]], [str(taken)])
        self.assertEqual((other.read_text(), taken.read_text()), ("## Z\n", "another"))
        self.assertFalse(self.workbench.history.done)
        # Asked again with the answer, as the window does.
        self.workbench.command_op(**dict(conflicts["request"], choices={str(taken): "rename"}))
        kept = taken.with_name("pixel-2.png")
        self.assertIn("![](content/image/pixel-2.png)", other.read_text())
        self.assertEqual((kept.read_text(), taken.read_text(), picture.read_text()),
                         ("picture", "another", "picture"))
        self.assertEqual(self.path.read_text(), STRUCTURED)
        self.workbench.command_undo()
        self.assertEqual((other.read_text(), kept.exists(), taken.read_text()), ("## Z\n", True, "another"))
        self.workbench.command_undo(redo=True)
        self.assertEqual(kept.read_text(), "picture")

    def test_undo_keeps_a_copy_that_another_file_came_to_name(self):
        self.picture()
        other, said = self.elsewhere()
        copy = other.parent / "content/image/pixel.png"
        for name, text in (("_part.qmd", "![](content/image/pixel.png)\n"),
                           ("theme.scss", ".a { background: url(content/image/pixel.png); }\n"),
                           ("style/theme.scss", ".a { background: url('../content/image/pixel.png'); }\n"),
                           ("plot.js", "show('pixel.png')\n")):
            self.workbench.command_clip(str(self.path), [self.node("Beta")])
            self.workbench.command_op("paste", str(other), target="doc")
            (other.parent / name).parent.mkdir(exist_ok=True)
            (other.parent / name).write_text(text)
            self.workbench.command_undo()
            self.assertEqual((other.read_text(), copy.exists()), ("## Z\n", True), name)
            (other.parent / name).unlink()
            copy.unlink()

    def test_undo_keeps_a_copy_when_ownership_is_unproven(self):
        self.picture()
        other, said = self.elsewhere()
        (self.path.parent / "_quarto.yml").write_text("resources:\n  - content/image/pixel.png\n")
        (other.parent / "_metadata.yml").write_text("resources:\n  - ../content/image/pixel.png\n")
        (other.parent / "_part.qmd").write_text("![](elsewhere/pixel.png) and not-pixel.png\n")
        self.workbench.command_clip(str(self.path), [self.node("Beta")])
        self.workbench.command_op("paste", str(other), target="doc")
        copy = other.parent / "content/image/pixel.png"
        self.assertTrue(copy.is_file())
        self.workbench.command_undo()
        self.assertTrue(copy.exists())

    def test_a_cut_pasted_elsewhere_moves_both_documents_in_one_step(self):
        picture = self.picture()
        other, said = self.elsewhere()
        self.workbench.command_clip(str(self.path), [self.node("Beta"), self.node("Part three", "section")],
                                    cut=True)
        self.workbench.command_op("paste", str(other), target="doc")
        moved = other.read_text()
        self.assertEqual(titles(qmd.parse(moved)), ["Z", "Beta", "Part three", "Epsilon"])
        self.assertNotIn("## Beta", self.path.read_text())
        self.assertIsNone(self.workbench.clipboard)
        # Never removed from the source, whatever moved away.
        self.assertTrue(picture.is_file())
        self.workbench.command_undo()
        self.assertEqual((self.path.read_text(), other.read_text()), (STRUCTURED, "## Z\n"))
        self.workbench.command_undo(redo=True)
        self.assertEqual(other.read_text(), moved)
        # A change made outside takes the step with it: nothing is written over it.
        other.write_text(moved + "\nmore\n")
        with self.assertRaisesRegex(qmd.EditError, "Nothing to undo"):
            self.workbench.command_undo()
        self.assertEqual(other.read_text(), moved + "\nmore\n")

    def test_a_destination_changed_outside_receives_nothing(self):
        self.picture()
        other, said = self.elsewhere()
        revision = self.workbench.document(str(other)).revision
        other.write_text("## Outside\n")
        with self.assertRaisesRegex(qmd.EditError, "changed"):
            self.workbench.command_op("move", str(self.path), ids=[self.node("Beta")], dstDoc=str(other),
                                      target="doc", dstRev=revision)
        self.assertEqual((self.path.read_text(), other.read_text()), (STRUCTURED, "## Outside\n"))
        self.assertFalse((other.parent / "content").exists())

    def test_a_cut_changed_outside_is_not_moved(self):
        self.workbench.command_clip(str(self.path), [self.node("Epsilon")], cut=True)
        changed = STRUCTURED.replace("## Epsilon", "## Epsilon\n\nwritten elsewhere")
        self.path.write_text(changed)
        with self.assertRaisesRegex(qmd.EditError, "cut it again"):
            self.op("paste", target="doc")
        self.assertEqual(self.path.read_text(), changed)


class Safety(unittest.TestCase):
    """What a structural edit must never do: take other lines than those of its slides."""

    def kept(self, text):
        """Deleting the first slide leaves the two others, or the edit is refused."""
        document = qmd.parse(text)
        try:
            result, _ = qmd.delete(document, [document.slides()[0].id])
        except qmd.EditError:
            return
        self.assertEqual(titles(qmd.parse(result)), ["B", "C"], result)

    def test_marks_q2_reads_as_text_swallow_nothing(self):
        for first in ("``` x ``` text", "- ```\n  x\n  ```", "1. ```bash\n   x\n   ```", "a \\<!-- b",
                      '[x]{data-a="<!--"}', "a `code\n<!-- ` b"):
            self.kept(f"## A\n\n{first}\n\n## B\n\nb\n\n## C\n\nc\n")

    def test_what_only_looks_like_a_boundary_starts_no_slide(self):
        for body in ("$$\na\n\n---\n\nb\n## q\n$$", "para\n___\nmore", "- a\n\n  ---\n\nz",
                     "text\u2028## not a heading\x0cstill the line"):
            self.assertEqual(titles(qmd.parse(f"## A\n\n{body}\n\n## B\n")), ["A", "B"], body)
        self.assertEqual(titles(qmd.parse("## A\n\n---\nfoo: 1\n---\n\n## B\n")), ["A", "B"])

    def test_an_indented_fence_closes_only_where_q2_closes_it(self):
        for closer, expected in (("   ```", ["A", "B"]), ("    ```", ["A"])):
            self.assertEqual(titles(qmd.parse(f"## A\n\n```\ncode\n{closer}\n\n## B\n")), expected)

    def test_front_matter_after_a_mark_or_blank_lines(self):
        for head in ("\ufeff", "\n\n"):
            text = head + "---\nformat: revealjs\n---\n\n## A\n\n## B\n"
            document = qmd.parse(text)
            self.assertEqual(titles(document), ["A", "B"])
            result, _ = qmd.move(document, [document.slides()[1].id], document.slides()[0].id, "before")
            self.assertTrue(result.startswith(head + "---\nformat: revealjs\n---\n\n## B\n"), repr(result))

    def test_unsure_documents_are_not_reorganised(self):
        for text, reason in (("## A\n\n```\ncode\n", "code block"), ("## A\n\n<!--\nx\n", "comment"),
                             ("<!-- BLOC: x -->\n\n## A\n\n<!-- /BLOC -->\n\ntail\n\n## B\n", "closing block")):
            document = qmd.parse(text)
            for operation in (lambda: qmd.delete(document, [document.slides()[0].id]),
                              lambda: qmd.new_slide(document, "doc"),
                              lambda: qmd.rename(document, document.slides()[0].id, "n")):
                with self.assertRaisesRegex(qmd.EditError, reason):
                    operation()

    def test_copies_leave_code_as_written(self):
        code = "```css\n.x { color: #fff; }\n```\n\n`f { #abc }`"
        document = qmd.parse(f"## A {{#alpha}}\n\n{code}\n")
        result, _ = qmd.duplicate(document, [document.slides()[0].id])
        self.assertEqual(result.count(code), 2, result)
        self.assertIn("{#alpha-2}", result)

    def test_a_title_comment_never_touches_the_content(self):
        document = qmd.parse("## B\n| a |\n|---|\n| 1 |\n")
        result, _ = qmd.rename(document, document.slides()[0].id, "Table")
        self.assertEqual(result, "## B\n<!-- title: Table -->\n\n| a |\n|---|\n| 1 |\n")

    def test_comments_between_slides_do_not_block_removal(self):
        text = "## B\ntext\n<!-- one -->\n## F\n\nn\n\n<!-- two -->\n## G\n\nz\n"
        document = qmd.parse(text)
        result, _ = qmd.delete(document, [document.slides()[1].id])
        self.assertEqual(titles(qmd.parse(result)), ["B", "G"])
        result, _ = qmd.move(document, [document.slides()[1].id], document.slides()[0].id, "before")
        self.assertEqual(titles(qmd.parse(result)), ["F", "B", "G"])

    def test_slide_level_of_the_project(self):
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "_quarto.yml").write_text("format:\n  revealjs:\n    slide-level: 3 # deeper\n")
            level = project.slide_level(Path(directory, "index.qmd"))
        self.assertEqual((level, titles(qmd.parse("### C\n", default_level=level))), (3, ["C"]))


class Writing(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def files(self, **contents):
        for name, text in contents.items():
            (self.root / name).write_text(text)
        return [str(self.root / name) for name in contents]

    def test_transfer_sync_faults_restore_both_documents(self):
        for failure in range(1, 5):
            with self.subTest(failure=failure):
                source, destination = self.files(a="moved", b="original")
                sync = os.fsync
                calls = 0

                def fail_once(fd):
                    nonlocal calls
                    calls += 1
                    if calls == failure:
                        raise OSError("injected sync failure")
                    sync(fd)

                with mock.patch("os.fsync", fail_once), self.assertRaises((OSError, qmd.EditError)):
                    project.commit({source: ("moved", ""), destination: ("original", "original moved")})
                self.assertEqual(project.read(source), "moved")
                self.assertEqual(project.read(destination), "original")

    def test_interrupt_after_source_replace_preserves_the_transfer(self):
        source, destination = self.files(a="moved", b="original")
        with mock.patch.object(project, "sync_directory",
                               side_effect=[None, KeyboardInterrupt, None, None]):
            with self.assertRaisesRegex(qmd.EditError, "restored and synced"):
                project.commit({source: ("moved", ""), destination: ("original", "original moved")})
        self.assertEqual(project.read(source), "moved")
        self.assertEqual(project.read(destination), "original")

    def test_unsynced_rollback_keeps_destination(self):
        source, destination = self.files(a="moved", b="original")
        with mock.patch.object(project, "sync_directory",
                               side_effect=[None, OSError("source sync"), OSError("rollback sync")]):
            with self.assertRaises(project.RecoveryRequired):
                project.commit({source: ("moved", ""), destination: ("original", "original moved")})
        self.assertEqual(project.read(destination), "original moved")

    def test_resource_retirement_sync_failure_restores_resource_and_text(self):
        deck, resource, aside = self.files(deck="uses image", image="bytes", stash="")
        sync = project.sync_directory
        calls = 0

        def fail_retirement(path):
            nonlocal calls
            calls += 1
            if calls == 3:
                raise OSError("injected unlink sync failure")
            sync(path)

        with mock.patch.object(project, "sync_directory", fail_retirement):
            with self.assertRaisesRegex(qmd.EditError, "restored and synced"):
                project.commit({deck: ("uses image", "")}, remove_files={resource: aside})
        self.assertEqual(project.read(deck), "uses image")
        self.assertEqual(project.read(resource), "bytes")

    def test_project_switch_discards_history_and_rejects_pending_undo(self):
        a, b = self.root / "a", self.root / "b"
        a.mkdir()
        b.mkdir()
        path = a / "deck.qmd"
        path.write_text(DECK)
        workbench = backend.Workbench()
        with mock.patch.object(backend, "emit"):
            workbench.command_open(a)
            workbench.history.apply({path: (DECK, DECK + "\nchanged\n")}, "edit")
            generation = workbench.course_generation
            with self.assertRaises(qmd.EditError):
                workbench.command_open(a / "missing")
            self.assertTrue(workbench.history.done)
            workbench.command_open(b)
            with self.assertRaisesRegex(qmd.EditError, "expired"):
                workbench.command_undo(generation=generation)
            with self.assertRaisesRegex(qmd.EditError, "Nothing"):
                workbench.command_undo()
            with self.assertRaisesRegex(qmd.EditError, "outside"):
                workbench.history.apply({path: (project.read(path), DECK)}, "edit")
            workbench.command_open(a)
            with self.assertRaisesRegex(qmd.EditError, "Nothing"):
                workbench.command_undo(redo=True)
        self.assertEqual(project.read(path), DECK + "\nchanged\n")

    def test_a_death_between_two_files_duplicates_and_never_loses(self):
        source, destination = self.files(a="kept\nmoved\n", b="other\n")
        real, order = project.write, []

        def write(path, text, expected=None, **options):
            real(path, text, expected, **options)
            order.append(str(path))
            if len(order) == 1:
                raise KeyboardInterrupt

        changes = {source: ("kept\nmoved\n", "kept\n"), destination: ("other\n", "other\nmoved\n")}
        with mock.patch.object(project, "write", write), self.assertRaises(KeyboardInterrupt):
            project.commit(changes)
        self.assertEqual(order, [destination, destination])

    def test_a_failed_multidocument_step_is_taken_back(self):
        source, destination = self.files(a="one two\n", b="x\n")
        real = project.write

        def write(path, text, expected=None, **options):
            if str(path) == source:
                raise qmd.EditError("changed meanwhile")
            real(path, text, expected, **options)

        history = project.History()
        with mock.patch.object(project, "write", write), self.assertRaises(qmd.EditError):
            history.apply({source: ("one two\n", "one\n"), destination: ("x\n", "x two\n")}, "move")
        self.assertEqual((Path(destination).read_text(), history.done), ("x\n", []))

    def test_recovery_copies_never_replace_one_another(self):
        copies = {project.recover(self.root / "r", self.root / "a.qmd", text) for text in ("1", "2", "3")}
        self.assertEqual(sorted(copy.read_text() for copy in copies), ["1", "2", "3"])

    def test_two_pictures_of_one_name_keep_their_references(self):
        source = self.root / "s"
        for folder in ("a-2", "sub"):
            (source / folder).mkdir(parents=True, exist_ok=True)
        (source / "a.png").write_text("top")
        (source / "sub/a.png").write_text("below")
        destination = self.root / "d"
        destination.mkdir()
        (destination / "a.png").write_text("taken")
        plan = resources.Plan(source / "index.qmd", destination / "index.qmd", boundary=self.root,
                              choices={str(destination / "a.png"): "rename"})
        text = plan.rewrite("![](a.png) ![](sub/a.png)")
        project.commit({}, plan.copies)
        self.assertEqual(text, "![](a-2.png) ![](sub/a.png)")
        self.assertEqual((destination / "a-2.png").read_text(), "top")


class Resilience(Saving):
    def test_mixed_line_endings_do_not_read_as_a_conflict(self):
        self.path.write_bytes(b"## A\r\n\r\none\n\n## B\n\ntwo\n")
        self.workbench.refresh(self.path)
        self.assertIn("saved", self.edit(4, "## B\n\ntwo\n", "## B\n\nmine\n"))

    def test_a_file_replaced_in_two_steps_stays_open(self):
        text = self.path.read_text()
        self.path.unlink()
        self.workbench.watch()
        self.path.write_text(text + "\nmore\n")
        self.workbench.watch()
        self.assertIn("external", [kind for kind, _ in self.events])
        self.assertIn("more", self.workbench.document(str(self.path)).text)

    def test_a_failed_write_is_answered_and_kept(self):
        with mock.patch.object(project, "write", side_effect=OSError("read-only")):
            self.edit(0, "## A\n\none\n", "## A\n\nmine\n")
        kind, values = self.events[-1]
        self.assertEqual((kind, values["token"]), ("unsaved", 1))
        self.assertEqual(Path(values["recovery"]).read_text(), "## A\n\nmine\n")

    def test_a_write_already_done_is_not_done_twice(self):
        base, sent = "## A\n\none\n", "## A\n\none\nmore\n"
        self.path.write_text(self.path.read_text().replace(base, sent))
        self.workbench.command_edit(str(self.path), 0, base, sent + "last\n", token=1, sent=sent)
        self.assertTrue(self.path.read_text().startswith(sent + "last\n\n## B"), self.path.read_text())

    def test_a_defect_answers_instead_of_stopping(self):
        with mock.patch.object(backend.Workbench, "command_completions", side_effect=IndexError("x")), \
                mock.patch("traceback.print_exc"):
            self.workbench.handle(json.dumps({"cmd": "completions", "doc": str(self.path)}))
        self.assertEqual(self.events[-1][0], "error")


class Quiz(unittest.TestCase):
    """One source slide, whatever its .quiz div holds."""

    QUIZ = ("## Which? {#which}\n\n::: {.quiz}\n\n- a\n- [b]{.correct}\n\n::: {.answer}\n\n"
            "## Why\n\n---\n\n```\n## code\n```\n\n:::\n\n:::\n\n")
    DECK = "## A\n\na\n\n" + QUIZ + "## B\n\nb\n"

    def test_moved_duplicated_hidden_and_named_as_one_slide(self):
        document = qmd.parse(self.DECK)
        self.assertEqual([(s.title, s.quiz) for s in document.slides()],
                         [("A", False), ("Which?", True), ("B", False)])
        quiz = slide(document, "Which?")
        moved = qmd.move(document, [quiz], slide(document, "A"), "before")[0]
        self.assertTrue(moved.startswith(self.QUIZ))
        copied = qmd.parse(qmd.duplicate(document, [quiz])[0])
        self.assertEqual([s.quiz for s in copied.slides()], [False, True, True, False])
        self.assertIn("## Which? {#which-2}", copied.text)
        hidden = qmd.parse(qmd.toggle_hidden(document, [quiz])[0])
        self.assertEqual([(s.hidden, s.quiz) for s in hidden.slides()][1], (True, True))
        self.assertEqual(qmd.toggle_hidden(hidden, [quiz])[0], self.DECK)
        named = qmd.rename(document, quiz, "Name")[0]
        self.assertIn("## Which? {#which}\n<!-- title: Name -->\n\n::: {.quiz}", named)
        first = qmd.parse(self.QUIZ)
        self.assertIn("title: Name", qmd.rename(first, first.slides()[0].id, "Name")[0])

    def test_parts_follow_the_slides_the_quiz_renders_to(self):
        document = qmd.parse(self.DECK)
        self.assertEqual([slide.parts for slide in document.slides()][::2], [[], []])
        quiz = document.slides()[1]
        question, answer = quiz.parts
        self.assertEqual((question["label"], question["start"], question["end"]), ("Question", quiz.start, quiz.end))
        self.assertEqual(answer["label"], "Answer")
        self.assertEqual(document.lines[answer["start"]], "::: {.answer}\n")
        self.assertEqual(document.lines[answer["end"] - 1], ":::\n")
        # One per direct .answer block; a div of that class further in is only content.
        source = ("## Q\n\n::: {.quiz}\n- a\n\n::: {.answer}\n::: {.answer}\nx\n:::\n:::\n\n"
                  ":::: answer\ny\n::::\n:::\n")
        parts = qmd.parse(source).slides()[0].parts
        self.assertEqual([part["label"] for part in parts], ["Question", "Answer 1", "Answer 2"])
        hidden = qmd.parse(qmd.toggle_hidden(document, [quiz.id])[0])
        self.assertEqual(hidden.slides()[1].parts, [])
        self.assertEqual(qmd.tree(document)["children"][1]["parts"], quiz.parts)

    def test_the_slide_folds_as_a_whole(self):
        document = qmd.parse(self.DECK)
        boxes = selection.structures(document, 0, len(document.lines))
        quiz = document.slides()[1]
        self.assertIn(("slide", quiz.start, document.content_end(quiz.start, quiz.end) - 1),
                      [(box["kind"], box["first"], box["last"]) for box in boxes])


class Mirror(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.source, self.target = Path(temporary.name, "source"), Path(temporary.name, "target")
        self.source.mkdir()
        self.target.mkdir()

    def put(self, name, text="x"):
        path = self.source / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def assert_mirrored(self):
        render.sync(*render.inventory(self.source), self.target)
        tree = lambda root: {path.relative_to(root).as_posix(): path.is_file() and path.read_bytes()
                             for path in root.rglob("*")}
        self.assertEqual(tree(self.target), tree(self.source))

    def test_deletions_renames_and_kind_changes(self):
        self.put("folder/a")
        self.put("leaf")
        self.put("tree/b")
        self.assert_mirrored()
        os.rename(self.source / "folder", self.source / "renamed")
        (self.source / "leaf").unlink()
        self.put("leaf/now/a/folder")
        shutil.rmtree(self.source / "tree")
        self.put("tree", "now a file")
        self.assert_mirrored()

    def test_changes_that_keep_size_and_time_or_are_read_only(self):
        kept, locked = self.put("kept", "a"), self.put("locked", "1")
        locked.chmod(0o444)
        self.assert_mirrored()
        time.sleep(0.02)                # past the granularity of change times
        status = kept.stat()
        kept.write_text("b")
        os.utime(kept, ns=(status.st_atime_ns, status.st_mtime_ns))
        locked.chmod(0o644)
        locked.write_text("22")
        locked.chmod(0o444)
        self.assert_mirrored()
        copy = self.target / "kept"
        before = copy.stat().st_ctime_ns
        self.assert_mirrored()
        self.assertEqual(copy.stat().st_ctime_ns, before, "unchanged files are not copied again")

    def test_generated_folders_stay_and_the_configured_output_is_not_copied(self):
        self.put("_quarto.yml", "project:\n  output-dir: ./build/\n")
        self.put("build/old.html")
        self.put("content/build/kept")
        self.put("docs/kept")
        (self.target / "_qwb").mkdir()
        (self.target / "_qwb/page.html").write_text("page")
        self.assertEqual(project.output_folder(self.source), "build")
        render.sync(*render.inventory(self.source, "build"), self.target)
        self.assertFalse((self.target / "build").exists())
        for name in ("_qwb/page.html", "content/build/kept", "docs/kept"):
            self.assertTrue((self.target / name).is_file(), name)

    def test_links_are_followed_only_inside_the_project_and_never_in_a_loop(self):
        self.put("shared/a.css", "shared")
        outside = self.source.parent / "outside"
        outside.mkdir()
        (outside / "secret").write_text("s")
        self.put("deck/index.qmd")
        for name, link in (("deck/shared", "../shared"), ("deck/style.css", "../shared/a.css"),
                           ("deck/up", ".."), ("deck/self", "."), ("deck/away", "../../outside"),
                           ("deck/secret", "../../outside/secret"), ("home", "/"),
                           ("shared/back", "../deck"), ("broken", "nowhere")):
            (self.source / name).symlink_to(link)
        refused = []
        folders, files = render.inventory(self.source, refused=refused)
        render.sync(folders, files, self.target)
        copied = sorted(path.relative_to(self.target).as_posix() for path in self.target.rglob("*")
                        if not path.is_dir())
        # What a link brings from inside is copied, once per way to it that does not come back.
        self.assertEqual(copied, ["deck/index.qmd", "deck/shared/a.css", "deck/style.css",
                                  "shared/a.css", "shared/back/index.qmd", "shared/back/style.css"])
        self.assertFalse([path for path in self.target.rglob("*") if path.is_symlink()])
        self.assertLessEqual({"deck/up", "deck/self", "deck/away", "deck/secret", "home",
                              "deck/shared/back"}, {path.relative_to(self.source).as_posix() for path in refused})
        refused = []
        files = render.lone_inventory(self.put("lone/talk.qmd", "![](away.svg)\n"), refused)[1]
        (self.source / "lone/away.svg").symlink_to("../../outside/secret")
        (self.source / "lone/content").symlink_to("../../outside")
        files = render.lone_inventory(self.source / "lone/talk.qmd", refused)[1]
        self.assertEqual([path.as_posix() for path in files], ["talk.qmd"])
        self.assertTrue(refused)
        # A link made inside the mirror, by executed code for one, is removed and not written through.
        shutil.rmtree(self.target / "shared")
        (self.target / "shared").symlink_to(outside)
        render.sync(*render.inventory(self.source), self.target)
        self.assertEqual(sorted(path.name for path in outside.iterdir()), ["secret"])
        self.assertFalse((self.target / "shared").is_symlink())

    def test_a_document_without_a_project_takes_what_it_names(self):
        document = self.put("talk.qmd", "![](docs/figure.svg)\n{{< include docs/part.qmd >}}\n"
                                        "![](../outside.svg)\n")
        self.put("docs/part.qmd", "![](deeper/in.svg)\n")
        self.put("docs/figure.svg")
        self.put("docs/deeper/in.svg")
        self.put("docs/unused.svg")
        self.put("content/a.csv")
        (self.source.parent / "outside.svg").write_text("x")
        files = render.lone_inventory(document)[1]
        self.assertEqual(sorted(path.as_posix() for path in files),
                         ["content/a.csv", "docs/deeper/in.svg", "docs/figure.svg", "docs/part.qmd", "talk.qmd"])
        (self.target / "talk.html").write_text("page")
        (self.target / "gone.css").write_text("x")
        render.sync(*render.lone_inventory(document), self.target, outputs={"talk.html"})
        self.assertTrue((self.target / "talk.html").is_file())
        self.assertFalse((self.target / "gone.css").exists())


class Live(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        (self.root / "deck").mkdir()
        self.watcher = watch.Watcher(project.EXCLUDED)
        self.addCleanup(os.close, self.watcher.fileno())
        self.assertTrue(self.watcher.watch([self.root, self.root / "deck"]))

    def seen(self):
        """The moves of what happened since, None when nothing calls for another look."""
        self.watcher.read()
        time.sleep(watch.QUIET + 0.05)
        return self.watcher.take()

    def test_only_what_may_change_the_list_is_looked_at(self):
        for name in ("image.png", ".index.qmd.tmp", "notes.txt"):
            (self.root / "deck" / name).write_text("x")
        (self.root / "dist").mkdir()
        self.assertIsNone(self.seen())
        for name in ("a.qmd", "_quarto.yml", "_metadata.yml"):
            (self.root / "deck" / name).write_text("x")
            self.assertEqual(self.seen(), [], name)
        (self.root / "new").mkdir()
        self.assertEqual(self.seen(), [])

    def test_moves_are_followed_and_a_replaced_file_is_not_one(self):
        source = self.root / "deck/a.qmd"
        source.write_text("x")
        self.seen()
        os.rename(self.root / "deck", self.root / "renamed")
        moves = self.seen()
        self.assertEqual(watch.moved(str(source), moves), str(self.root / "renamed/a.qmd"))
        self.assertEqual(watch.moved(str(self.root / "deckled.qmd"), moves), str(self.root / "deckled.qmd"))
        # The watch of a renamed folder goes by its new name.
        self.watcher.watch([self.root, self.root / "renamed"])
        os.rename(self.root / "renamed/a.qmd", self.root / "renamed/b.qmd")
        self.assertEqual(self.seen(), [(str(self.root / "renamed/a.qmd"), str(self.root / "renamed/b.qmd"))])
        (self.root / "renamed/.b.tmp").write_text("y")
        os.replace(self.root / "renamed/.b.tmp", self.root / "renamed/b.qmd")
        self.assertEqual(self.seen(), [])

    def test_the_backend_says_what_became_of_each_presentation(self):
        events = []
        (self.root / "deck/a.qmd").write_text("---\nformat: revealjs\n---\n\n## A\n")
        (self.root / "deck/b.qmd").write_text("---\nformat: revealjs\n---\n\n## B\n")
        workbench = backend.Workbench()
        with mock.patch.object(backend, "emit", lambda kind, **values: events.append((kind, values))), \
                mock.patch.object(backend, "STATE", self.root / "state"):
            workbench.command_open(str(self.root))
            a, b = (str(self.root / f"deck/{name}.qmd") for name in "ab")
            events.clear()
            workbench.rescan([])
            self.assertEqual(events, [])
            # Moved without a rename being seen: told by its text.
            text = Path(a).read_text()
            c = str(self.root / "c.qmd")
            Path(c).write_text(text)
            os.unlink(a)
            os.unlink(b)
            workbench.rescan([])
            listed = dict(events)["presentations"]
            self.assertEqual((listed["renamed"], listed["removed"]), ({a: c}, [b]))
            # Typing whose file is gone is kept whole, and written back where asked.
            workbench.current = c
            os.unlink(c)
            workbench.command_orphan(c, 4, "## A\n", "## Changed\n", token=1)
            copy = Path(dict(events)["orphaned"]["recovery"])
            self.assertEqual(copy.read_text(), text.replace("## A", "## Changed"))
            workbench.command_restore(c, 4, "## A\n", "## Changed\n", token=1)
            self.assertEqual(Path(c).read_text(), text.replace("## A", "## Changed"))
            with self.assertRaisesRegex(qmd.EditError, "there again"):
                workbench.command_restore(c, 4, "## Changed\n", "## Other\n")

    def test_a_renamed_file_keeps_its_undo_steps(self):
        old, new = self.root / "a.qmd", self.root / "b.qmd"
        old.write_text("one\n")
        history = project.History()
        history.apply({str(old): ("one\n", "two\n")}, "typing")
        os.rename(old, new)
        history.rename(str(old), str(new))
        history.step()
        self.assertEqual(new.read_text(), "one\n")

    def test_fragments_and_documentation_are_no_presentations(self):
        (self.root / "_quarto.yml").write_text("format: revealjs\n")
        files = {"a.qmd": "## A\n\n{{< include _x.qmd >}}\n\n```\n{{{< include b.qmd >}}}\n```\n",
                 "_x.qmd": "{{< include part.qmd >}}\n", "part.qmd": "## P\n", "b.qmd": "## B\n",
                 "README.qmd": "## R\n", "docs/notes.qmd": "## N\n",
                 "docs/talk.qmd": "---\nformat: revealjs\n---\n"}
        for name, text in files.items():
            (self.root / name).parent.mkdir(exist_ok=True)
            (self.root / name).write_text(text)
        found = project.presentations(project.documents(self.root))
        self.assertEqual([path.relative_to(self.root).as_posix() for path in found],
                         ["a.qmd", "b.qmd", "docs/talk.qmd"])


class Alignment(unittest.TestCase):
    def deck(self, *slides):
        return [{"id": identifier, "title": title, "quiz": quiz} for identifier, title, quiz in slides]

    def test_quiz_groups_and_hidden_slides(self):
        document = qmd.parse('## A\n\n## H {visibility="hidden"}\n\n## Q\n\n::: {.quiz}\n- a\n:::\n\n## B\n')
        mapping, exact = render.align(document, self.deck(
            ("a", "A", ""), ("q", "Question 1", "1"), ("r", "Answer 1", "1"), ("b", "B", "")))
        self.assertTrue(exact)
        self.assertEqual(sorted(mapping.values()), [[0], [1, 2], [3]])

    def test_extra_rendered_slide_does_not_shift_the_others(self):
        document = qmd.parse("## A\n\n## B\n")
        mapping, exact = render.align(document, self.deck(("a", "A", ""), ("x", "Generated", ""), ("b", "B", "")))
        self.assertFalse(exact)
        self.assertEqual([mapping[node.id] for node in document.slides()], [[0], [2]])


Q2 = shutil.which("q2") or os.access(Path.home() / ".local/bin/q2", os.X_OK)


class Presenting(unittest.TestCase):
    """Present opens the deck of what the document holds now, never an older one."""

    def setUp(self):
        self.events, self.pages = [], []
        patcher = mock.patch.object(backend, "emit", lambda kind, **values: self.events.append((kind, values)))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.renderer = backend.Renderer()
        self.renderer.show = self.pages.append

    def rendered(self, source):
        self.renderer.decks["/c.qmd"] = {"page": "/c.html", "key": source}

    def states(self):
        return [values["state"] for kind, values in self.events if kind == "present"]

    def test_an_up_to_date_deck_opens_without_rendering(self):
        self.renderer.request(Path("/c.qmd"), "a")
        self.renderer.take("render")
        self.rendered("a")
        self.renderer.present(Path("/c.qmd"), "a")
        self.assertEqual((self.pages, self.states()), (["/c.html"], ["open"]))
        self.assertIsNone(self.renderer.next_render)

    def test_an_outdated_deck_is_rendered_first(self):
        self.rendered("a")
        self.renderer.present(Path("/c.qmd"), "b")
        self.assertEqual((self.pages, self.states()), ([], ["waiting"]))
        self.assertIsNotNone(self.renderer.take("render"))
        self.renderer.presentation_failed("/c.qmd")
        self.assertEqual((self.pages, self.states()), ([], ["waiting", "failed"]))

    def test_opening_another_document_gives_up_the_wait(self):
        self.renderer.present(Path("/c.qmd"), "a")
        self.renderer.request(Path("/d.qmd"), "d")
        self.assertEqual((self.states(), self.renderer.presenting), (["waiting", "failed"], None))


class Watched(unittest.TestCase):
    """The command of a render: its result, and nothing left of it when it takes too long."""

    def test_result(self):
        with tempfile.TemporaryDirectory() as directory:
            found = render.watched(["sh", "-c", "pwd; echo lost >&2; exit 3"], directory, 10)
            self.assertEqual((found.returncode, found.stdout.strip(), found.stderr),
                             (3, os.path.realpath(directory), "lost\n"))

    def test_too_long_ends_what_it_had_started(self):
        with tempfile.TemporaryDirectory() as directory:
            child = Path(directory) / "child"
            with self.assertRaises(subprocess.TimeoutExpired):
                render.watched(["sh", "-c", 'sleep 60 & echo $! > child; wait'], directory, 0.5)
            stat = Path(f"/proc/{child.read_text().strip()}/stat")
            # Killed; it may still wait to be collected, or be collected while it is looked at.
            try:
                state = stat.read_text().rsplit(")", 1)[1].split()[0]
            except (FileNotFoundError, ProcessLookupError):
                return
            self.assertEqual(state, "Z")


class PreviewImages(unittest.TestCase):
    """The window loads an image a while after being told of it: the next ones must not remove it."""

    def test_the_images_just_announced_stay(self):
        with tempfile.TemporaryDirectory() as directory:
            renderer = backend.Renderer()
            page = Path(directory) / "deck.html"
            renderer.decks["a.qmd"] = {"page": str(page), "indexes": {"s": [0]}, "positions": [(0, 0, 0)]}
            renderer.deck = mock.Mock(page=page)
            renderer.deck.capture.side_effect = lambda index, target, fragment: target.write_bytes(b"x")
            announced = []
            with mock.patch.object(backend, "CACHE", Path(directory)), \
                    mock.patch.object(backend, "emit", lambda kind, **values: announced.append(values["path"])):
                for _ in range(backend.PREVIEWS_KEPT * 3):
                    renderer.preview("a.qmd", "s", 0, -1)
                    recent = announced[-backend.PREVIEWS_KEPT:]
                    self.assertTrue(all(Path(path).is_file() for path in recent), recent)
            self.assertEqual(len(list((Path(directory) / "preview").iterdir())), backend.PREVIEWS_KEPT)


class SyntaxProjection(unittest.TestCase):
    def test_where_slides_end_in_the_lines_shown(self):
        source = "## A\n\na\n\n## B\n<!--\n## H\n\nh\n-->\n\n## C\nc\n"
        document = qmd.parse(source)

        def gaps(start, end):
            return [(gap["line"], gap["apart"]) for gap in qmd.gaps(document, start, end)]

        # Before the next slide, inside the commented-out one, at the end of the file.
        self.assertEqual(gaps(0, 13), [(4, True), (5, True), (9, False), (13, False)])
        self.assertEqual(gaps(0, 3), [(3, False)])
        self.assertEqual(gaps(11, 13), [(13, False)])
        # One slide shown alone, with the next one touching it.
        self.assertEqual(gaps(4, 5), [(5, True)])

    def test_slides_end_after_the_fences_closing_their_divs(self):
        quiz = ("## Quiz\n\n::: {.quiz}\n- [A]{.correct}\n\n::: {.answer}\none\n:::\n\n"
                "::: {.answer}\ntwo\n:::\n:::\n")
        slides = [quiz, "## Simple\n\n::: {.note}\nx\n:::\n",
                  "## Nested\n\n:::: {.columns}\n::: {.column}\nx\n:::\n::::\n",
                  "## Successive\n\n::: a\nx\n:::\n\n::: b\ny\n:::\n", "## Plain\n\ntext\n", quiz]
        # Apart or touching, and hidden in a comment: there the room stays inside it.
        for separator in ("\n", ""):
            source = separator.join(slides)
            document = qmd.parse(source)
            expected = [slide.end for slide in document.slides()]
            self.assertEqual([gap["line"] for gap in qmd.gaps(document, 0, len(document.lines))], expected)
            for slide in document.slides():
                found, = qmd.gaps(document, slide.start, slide.end)
                self.assertEqual(found["line"], slide.end)
            self.assertEqual(document.text, source)
        hidden = qmd.parse(qmd.toggle_hidden(qmd.parse("## A\n\n" + quiz), ["s2"])[0])
        _, found = qmd.gaps(hidden, 0, len(hidden.lines))
        self.assertEqual(hidden.lines[found["line"]].strip(), "-->")
        self.assertEqual(hidden.lines[found["line"] - 1].strip(), ":::")

    def test_the_file_may_hold_the_buffer_without_its_unused_lines(self):
        self.assertEqual(syntax.compose("a\nB\nc\n", 1, "b\n", "B\n\n\n", "B\n"),
                         ("a\nB\n\n\n\nc\n", 1, 4))

    def test_the_buffer_replaces_the_lines_it_came_from(self):
        source = "a\nb\nc\nd\n"
        self.assertEqual(syntax.compose(source, 1, "b\n", "B\nnew"), ("a\nB\nnew\nc\nd\n", 1, 2))
        # The file already holds the buffer: the save was not yet announced to the editor.
        self.assertEqual(syntax.compose("a\nB\nnew\nc\n", 1, "b\n", "B\nnew")[0], "a\nB\nnew\nc\n")

    def test_tokens_of_the_selection_only(self):
        lines, fresh = syntax.project([(0, 0, 1, "a"), (2, 1, 3, "b"), (5, 0, 1, "c")], [], 2, 2)
        self.assertEqual((lines, fresh), ([[[1, 3, "b"]], []], 2))

    def test_lines_after_a_parse_error_are_not_fresh(self):
        tokens = [(0, 0, 2, "h"), (4, 0, 1, "p")]
        self.assertEqual(syntax.project(tokens, [(4, "Q-2-13")], 2, 6)[1], 2)
        self.assertEqual(syntax.project(tokens, [(4, "Q-2-13")], 6, 2)[1], 0)
        # Bad YAML does not stop the analysis of what follows.
        self.assertEqual(syntax.project(tokens, [(1, "Q-1-1")], 2, 8)[1], 8)


@unittest.skipUnless(Q2, "q2 is not installed")
class SyntaxServer(unittest.TestCase):
    SOURCE = ("---\ntitle: x\n---\n\n## One\n\n```{python}\nimport os\n```\n\n## Two é😀 {.a}\n\n"
              "**b**\n\n## Three\n\n- c\n")

    def setUp(self):
        self.server = syntax.LanguageServer()
        self.addCleanup(self.server.stop)

    def shown(self, start, count, text=None):
        base = "".join(line + "\n" for line in self.SOURCE.splitlines()[start:start + count])
        return syntax.highlight(self.server, "file:///tmp/qwb-test.qmd", self.SOURCE, start, base,
                                base[:-1] if text is None else text)

    def types(self, line):
        return [token[2] for token in line]

    def test_a_partial_selection_keeps_the_context_of_the_document(self):
        lines, fresh = self.shown(7, 1)
        self.assertEqual(fresh, 1)
        self.assertIn("keyword", self.types(lines[0]))

    def test_positions_are_utf16(self):
        heading = self.shown(10, 1)[0][0]
        attribute = next(token for token in heading if token[2] == "qmdAttribute")
        self.assertEqual(attribute[0], len("## Two é😀 ".encode("utf-16-le")) // 2)

    def test_an_error_in_the_selection_stops_the_fresh_lines(self):
        lines, fresh = self.shown(10, 7, "## Two\n\n**b\n\n## Three\n\n- c")
        self.assertEqual((len(lines), fresh), (7, 2))

    def test_an_error_above_the_selection_leaves_it_coloured(self):
        source = self.SOURCE.replace("## One", "a **b")
        lines, fresh = syntax.highlight(self.server, "file:///tmp/qwb-test.qmd", source, 14,
                                        "## Three\n\n- c\n", "## Three\n\n- c")
        self.assertEqual(fresh, 3)
        self.assertIn("qmdListMarker", self.types(lines[2]))

    def test_what_q2_does_not_tell_apart(self):
        # Documented differences with Zed. A failure here means q2 became finer: map its new tokens.
        source = '{{< video a.mp4 n=2 >}}\n\n[span]{.a}\n\n::: {.b}\nx\n:::\n'
        tokens, _ = self.server.analyse("file:///tmp/qwb-test.qmd", source)
        self.assertEqual([(line, column, kind) for line, column, _, kind in tokens],
                         [(0, 0, "qmdShortcode"), (2, 6, "qmdAttribute"), (4, 4, "qmdAttribute")])

    def test_a_dead_server_is_started_again(self):
        self.shown(4, 1)
        self.server.process.kill()
        self.server.process.wait()
        self.assertIn("qmdHeading", self.types(self.shown(4, 1)[0][0]))


class SyntaxWithoutServer(unittest.TestCase):
    def test_unavailable_is_announced_once_and_given_up(self):
        events = []
        worker = syntax.Highlighter(lambda kind, **values: events.append((kind, values)), command=["false"])
        for token in range(syntax.FAILURES + 2):
            worker.answer("/tmp/x.qmd", "a\n", 0, "a\n", "a", token)
        self.assertEqual([kind for kind, _ in events].count("notice"), 1)
        answers = [values for kind, values in events if kind == "syntax"]
        self.assertEqual(len(answers), syntax.FAILURES + 2)
        self.assertTrue(all(values["unavailable"] for values in answers))


class SyntaxColours(unittest.TestCase):
    def test_the_colours_are_those_of_the_bulle_theme(self):
        # The Bulle theme of Zed, as it was when the Workbench left the dotfiles.
        expected = {
            "Title": "#dce1de",
            "Keyword": "#96cbfe",
            "LinkText": "#dad085",
            "Function": "#a8ff60",
            "Attribute": "#c6c5fe",
            "Comment": "#7fb069",
            "Constant": "#ff73fd",
            "Punctuation": "#c5c8c6"}
        config = (Path(__file__).resolve().parents[1] / "src/ui/Config.qml").read_text()
        for token, colour in expected.items():
            found = re.search(rf'syntax{token}: "(#[0-9a-f]{{6}})"', config)
            self.assertEqual(found[1], colour, token)


if __name__ == "__main__":
    unittest.main()
