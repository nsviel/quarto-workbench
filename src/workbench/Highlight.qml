import QtQuick
import Dotfiles.Workbench
import "../core/ui" as Shared

// Loaded on its own: the editor stays usable when the plugin is not built.
Item {
    property alias editor: highlighter.editor

    function apply(lines, fresh) {
        highlighter.apply(lines, fresh);
    }

    function reset() {
        highlighter.reset();
    }

    function painted(line) {
        return highlighter.painted(line);
    }

    function colors() {
        return highlighter.colors();
    }

    // False when this Qt no longer has what hiding lines needs.
    readonly property bool foldable: highlighter.foldable === true

    function hide(ranges) {
        highlighter.hide(ranges);
    }

    function replace(position, before, after) {
        return highlighter.replace(position, before, after);
    }

    QmdHighlighter {
        id: highlighter

        swatch: 14

        // Q2's token types, coloured as the Zed extension colours the same things under Bulle.
        styles: {
            const config = Shared.Config;
            const result = {
                bloc: {color: config.certificate, bold: true},
                comment: {color: config.syntaxComment, italic: true},
                qmdHeading: {color: config.syntaxTitle, bold: true},
                qmdEmphasis: {color: config.syntaxKeyword, italic: true},
                qmdStrong: {color: config.syntaxKeyword, bold: true},
                qmdStrikethrough: {color: config.text, strike: true},
                qmdError: {color: config.danger}
            };
            const groups = [
                [config.syntaxKeyword, ["qmdPunctuation", "qmdQuote", "qmdInlineCode", "qmdCodeBlock",
                    "qmdCodeInfo", "qmdMath", "qmdTag", "string", "keyword", "label", "operator", "class",
                    "type"]],
                [config.syntaxFunction, ["qmdLinkUrl", "qmdImageUrl", "qmdShortcode", "function", "regexp"]],
                [config.syntaxLinkText, ["qmdLinkText", "qmdImageText", "qmdEscape"]],
                [config.syntaxAttribute, ["qmdAttribute", "decorator", "property", "variable"]],
                [config.syntaxConstant, ["qmdBoolean", "qmdConstant", "number"]],
                [config.syntaxPunctuation, ["qmdListMarker", "qmdFence", "qmdFrontMatterFence",
                    "qmdEmbedded", "qmdCodeMarkup", "qmdCodePunctuation", "namespace"]]
            ];
            for (const [color, types] of groups)
                for (const type of types)
                    result[type] = {color};
            result.qmdLinkText.italic = true;
            result.qmdImageText.italic = true;
            result.qmdLinkTitle = {color: config.syntaxKeyword};
            return result;
        }
    }
}
