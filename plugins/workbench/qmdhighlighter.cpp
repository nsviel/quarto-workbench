#include "qmdhighlighter.hpp"

#include <QRegularExpression>
#include <QTextBlock>
#include <QTextCursor>
#include <QTextDocument>
#include <QTextLayout>

namespace {
// Block state inside an HTML comment left open by an earlier line.
constexpr int Comment = 1;

using Span = QmdHighlighter::Span;
using Line = QmdHighlighter::Line;

// What a block is painted from while its text waits for a new analysis.
struct Data : QTextBlockUserData {
    Line line;
};

// The spans that still hold once the text of their line changed: before the edit, after it (moved
// with the text), or around it.
QList<Span> follow(const Line &line, const QString &text) {
    if (line.text == text)
        return line.spans;
    const int before = line.text.size();
    const int after = text.size();
    const int shortest = qMin(before, after);
    int head = 0;
    while (head < shortest && line.text[head] == text[head])
        ++head;
    int tail = 0;
    while (tail < shortest - head && line.text[before - 1 - tail] == text[after - 1 - tail])
        ++tail;
    QList<Span> kept;
    for (const Span &span : line.spans) {
        const int end = span.start + span.length;
        if (end <= head)
            kept.append(span);
        else if (span.start >= before - tail)
            kept.append({span.start + after - before, span.length, span.type});
        else if (span.start < head && end > before - tail)
            kept.append({span.start, span.length + after - before, span.type});
    }
    return kept;
}

// CSS colour values of a line, as [start, length].
QList<std::pair<int, int>> colorValues(const QString &text) {
    static const QRegularExpression value(
        QStringLiteral(R"(#(?:[0-9a-f]{8}|[0-9a-f]{6}|[0-9a-f]{3,4})(?![\w-]))"
                       R"(|(?<![\w-])(?:rgb|hsl)a?\(\s*N(?:(?:\s*,\s*|\s+)N){2}(?:\s*[,/]\s*N)?\s*\))")
            .replace(u'N', QStringLiteral(R"((?:[-+]?(?:\d*\.)?\d+(?:%|deg|turn|rad)?))")),
        QRegularExpression::CaseInsensitiveOption);
    // A fragment of a link, or an identifier in an attribute block.
    static const QRegularExpression anchor(QStringLiteral(
        R"((?:\]\(\s*|href\s*=\s*["']|url\(\s*["']?|\{\s*(?:(?:[.#][\w-]+|[\w-]+=(?:"[^"]*"|'[^']*'|[^\s{}"']+))\s+)*)$)"));
    static const QRegularExpression digits(QStringLiteral(R"(^#\d{3,4}$)"));

    QList<std::pair<int, int>> found;
    for (auto matches = value.globalMatch(text); matches.hasNext();) {
        const auto match = matches.next();
        const int start = match.capturedStart();
        if (match.captured().startsWith(u'#')) {
            const QChar before = start ? text[start - 1] : QChar(u' ');
            if (before.isLetterOrNumber() || QStringLiteral("_&#/-{.?").contains(before))
                continue;
            // At the start of a line, "#add {" is a style selector.
            if (!start && text.contains(u'{'))
                continue;
            const QString head = text.left(start);
            if (head.contains(anchor))
                continue;
            // "#100" is a number in prose, a colour only as the value of something.
            if (digits.match(match.captured()).hasMatch() && !head.contains(u':') && !head.contains(u'=')
                    && !QStringLiteral("\"'").contains(before))
                continue;
        }
        found.append({start, static_cast<int>(match.capturedLength())});
    }
    return found;
}
}

QmdHighlighter::QmdHighlighter(QObject *parent) : QSyntaxHighlighter(parent) {
    connect(this, &QmdHighlighter::stylesChanged, this, &QSyntaxHighlighter::rehighlight);
    connect(this, &QmdHighlighter::swatchChanged, this, &QSyntaxHighlighter::rehighlight);
}

void QmdHighlighter::setEditor(QQuickTextDocument *editor) {
    if (m_editor == editor)
        return;
    m_editor = editor;
    setDocument(editor ? editor->textDocument() : nullptr);
    emit editorChanged();
}

void QmdHighlighter::apply(const QVariantList &lines, int fresh) {
    if (!document())
        return;
    // Lines are matched with those of the last analysis by their text, from both ends: Qt's block
    // data stays on the upper block when lines are inserted, so it cannot follow them.
    QStringList texts;
    for (QTextBlock block = document()->begin(); block.isValid(); block = block.next())
        texts.append(block.text());
    const int before = m_lines.size();
    const int after = texts.size();
    const int shortest = qMin(before, after);
    int head = 0;
    while (head < shortest && m_lines[head].text == texts[head])
        ++head;
    int tail = 0;
    while (tail < shortest - head && m_lines[before - 1 - tail].text == texts[after - 1 - tail])
        ++tail;
    QList<Line> applied;
    int number = 0;
    // One edit block for all the lines: the TextEdit is told once. Told once per line, it and the
    // editor went through the whole text as many times as it has lines.
    QTextCursor batch(document());
    batch.beginEditBlock();
    for (QTextBlock block = document()->begin(); block.isValid(); block = block.next(), ++number) {
        QList<Span> spans;
        for (const QVariant &value : lines.value(number).toList()) {
            const QVariantList span = value.toList();
            if (span.size() == 3)
                spans.append({span[0].toInt(), span[1].toInt(), span[2].toString()});
        }
        if (number >= fresh) {
            // Edited in place, or else untouched above or below the lines added or removed.
            int old = -1;
            if (number < head || (before == after && number < before))
                old = number;
            else if (number >= after - tail)
                old = number + before - after;
            const QList<Span> kept = old < 0 ? QList<Span>() : follow(m_lines[old], texts[number]);
            if (!kept.isEmpty())
                spans = kept;
        }
        applied.append({texts[number], spans});
        const auto *data = static_cast<Data *>(block.userData());
        if (data && data->line.text == texts[number] && data->line.spans == spans)
            continue;
        auto *next = new Data;
        next->line = applied.last();
        block.setUserData(next);
        rehighlightBlock(block);
    }
    m_lines = applied;
    batch.endEditBlock();
}

void QmdHighlighter::reset() {
    m_lines.clear();
    if (!document())
        return;
    for (QTextBlock block = document()->begin(); block.isValid(); block = block.next())
        block.setUserData(nullptr);
    rehighlight();
}

QVariantList QmdHighlighter::painted(int line) const {
    QVariantList result;
    const QTextBlock block = document() ? document()->findBlockByNumber(line) : QTextBlock();
    if (!block.isValid() || !block.layout())
        return result;
    for (const auto &range : block.layout()->formats())
        result.append(QVariant(QVariantList{range.start, range.length, range.format.foreground().color().name()}));
    return result;
}

QVariantList QmdHighlighter::colors() const {
    QVariantList result;
    if (!document() || m_swatch <= 0)
        return result;
    for (QTextBlock block = document()->begin(); block.isValid(); block = block.next()) {
        if (!block.isVisible())
            continue;
        const QString text = block.text();
        for (const auto &[start, length] : colorValues(text))
            result.append(QVariant(QVariantList{block.position() + start, text.mid(start, length)}));
    }
    return result;
}

bool QmdHighlighter::replace(int position, const QString &before, const QString &after) {
    if (!document() || position < 0 || position + before.size() > document()->characterCount() - 1)
        return false;
    QTextCursor cursor(document());
    cursor.setPosition(position);
    cursor.setPosition(position + before.size(), QTextCursor::KeepAnchor);
    if (cursor.selectedText() != before)
        return false;
    cursor.insertText(after);
    return true;
}

bool QmdHighlighter::foldable() const {
    const QObject *item = m_editor ? m_editor->parent() : nullptr;
    return item && item->metaObject()->indexOfMethod("updateSize()") >= 0
        && item->metaObject()->indexOfMethod("updateWholeDocument()") >= 0;
}

void QmdHighlighter::hide(const QVariantList &ranges) {
    // Hiding lines that cannot be redrawn would show a text that is not the one edited.
    if (!document() || !foldable())
        return;
    QList<bool> out(document()->blockCount(), false);
    for (const QVariant &value : ranges) {
        const QVariantList range = value.toList();
        if (range.size() != 2)
            continue;
        const int last = qMin<int>(range[1].toInt(), out.size() - 1);
        for (int line = qMax(range[0].toInt(), 0); line <= last; ++line)
            out[line] = true;
    }
    bool hiding = false;
    int from = -1;
    int to = 0;
    int number = 0;
    for (QTextBlock block = document()->begin(); block.isValid(); block = block.next(), ++number) {
        const bool hidden = out.value(number);
        hiding = hiding || hidden;
        if (block.isVisible() != hidden)
            continue;
        block.setVisible(!hidden);
        if (from < 0)
            from = block.position();
        to = block.position() + block.length();
    }
    const bool changed = from >= 0;
    // Told once, over everything that moved.
    if (changed)
        document()->markContentsDirty(from, to - from);
    // TextEdit does not notice visibility: it keeps its height and what it drew. Its own slots,
    // reached by name, redo both without reporting a change of text.
    QObject *item = m_editor ? m_editor->parent() : nullptr;
    if (!item || (!changed && !hiding))
        return;
    if (changed)
        QMetaObject::invokeMethod(item, "updateSize");
    QMetaObject::invokeMethod(item, "updateWholeDocument");
}

QTextCharFormat QmdHighlighter::style(const QString &name) const {
    QTextCharFormat format;
    const QVariantMap style = m_styles.value(name).toMap();
    if (style.isEmpty())
        return format;
    format.setForeground(style.value(QStringLiteral("color")).value<QColor>());
    if (style.value(QStringLiteral("bold")).toBool())
        format.setFontWeight(QFont::Bold);
    format.setFontItalic(style.value(QStringLiteral("italic")).toBool());
    format.setFontStrikeOut(style.value(QStringLiteral("strike")).toBool());
    return format;
}

void QmdHighlighter::highlightBlock(const QString &text) {
    setCurrentBlockState(-1);
    const auto *data = static_cast<Data *>(currentBlockUserData());
    const QList<Span> spans = data ? follow(data->line, text) : QList<Span>();
    for (const Span &span : spans)
        setFormat(span.start, span.length, style(span.type));

    // Comments, also while they are being typed and not yet closed. `<!--` that Q2 sees as part
    // of something else, such as code, is left alone.
    const auto quoted = [&spans](int at) {
        for (const Span &span : spans)
            if (span.start <= at && at < span.start + span.length)
                return span.type != u"comment";
        return false;
    };
    int from = previousBlockState() == Comment ? 0 : text.indexOf(u"<!--");
    while (from >= 0) {
        if (previousBlockState() != Comment && quoted(from)) {
            from = text.indexOf(u"<!--", from + 4);
            continue;
        }
        const int close = text.indexOf(u"-->", from);
        const int end = close < 0 ? text.size() : close + 3;
        setFormat(from, end - from, style(QStringLiteral("comment")));
        if (close < 0) {
            setCurrentBlockState(Comment);
            break;
        }
        from = text.indexOf(u"<!--", end);
    }

    // Block markers stand out among comments.
    static const QRegularExpression marker(QStringLiteral(R"(^\s*<!--\s*/?\s*(BLOC|BLOCK)\b.*?-->\s*$)"));
    if (marker.match(text).hasMatch())
        setFormat(0, text.size(), style(QStringLiteral("bloc")));

    // A wider advance after the character before a colour: room for its square, without a byte
    // added to the text.
    if (m_swatch > 0)
        for (const auto &value : colorValues(text)) {
            if (!value.first)
                continue;
            QTextCharFormat spaced = format(value.first - 1);
            spaced.setFontLetterSpacingType(QFont::AbsoluteSpacing);
            spaced.setFontLetterSpacing(m_swatch);
            setFormat(value.first - 1, 1, spaced);
        }
}
