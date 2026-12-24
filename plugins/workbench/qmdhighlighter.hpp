#pragma once

#include <QList>
#include <QPointer>
#include <QQuickTextDocument>
#include <QSyntaxHighlighter>
#include <QVariant>
#include <QtQml/qqmlregistration.h>

// Paints the syntax tokens Q2 finds onto a QML TextEdit. It only sets formats: the text is never
// changed, and it has no grammar of its own beyond block markers and comments.
class QmdHighlighter : public QSyntaxHighlighter {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QQuickTextDocument *editor READ editor WRITE setEditor NOTIFY editorChanged)
    // Token type, or "bloc", "comment": {color, bold, italic, strike}.
    Q_PROPERTY(QVariantMap styles MEMBER m_styles NOTIFY stylesChanged)
    // Room, in pixels, opened before each colour value for its square. 0 leaves the text as it is.
    Q_PROPERTY(int swatch MEMBER m_swatch NOTIFY swatchChanged)
    // Whether this Qt has what hide() needs to redraw the editor.
    Q_PROPERTY(bool foldable READ foldable NOTIFY editorChanged)

public:
    struct Span {
        int start;
        int length;
        QString type;
        bool operator==(const Span &) const = default;
    };
    struct Line {
        QString text;
        QList<Span> spans;
    };

    explicit QmdHighlighter(QObject *parent = nullptr);
    QQuickTextDocument *editor() const { return m_editor; }
    void setEditor(QQuickTextDocument *editor);
    bool foldable() const;

    // One list of [column, length, type] per line. Lines from `fresh` on were not analysed: they
    // keep what they had, as far as their text still holds those positions.
    Q_INVOKABLE void apply(const QVariantList &lines, int fresh);
    Q_INVOKABLE void reset();
    // [column, length, colour] of what is painted on a line, for the tests.
    Q_INVOKABLE QVariantList painted(int line) const;
    // [position, value] of the colour values that have room before them.
    Q_INVOKABLE QVariantList colors() const;
    // Replace `before` by `after` at `position`, in one edit; false when the text is not there.
    Q_INVOKABLE bool replace(int position, const QString &before, const QString &after);
    // Keep the lines of each [first, last] out of sight and show all others. The text, its formats
    // and its undo history are untouched.
    Q_INVOKABLE void hide(const QVariantList &ranges);

signals:
    void editorChanged();
    void stylesChanged();
    void swatchChanged();

protected:
    void highlightBlock(const QString &text) override;

private:
    QTextCharFormat style(const QString &name) const;

    QPointer<QQuickTextDocument> m_editor;
    QVariantMap m_styles;
    QList<Line> m_lines;            // as last applied
    int m_swatch = 0;
};
