.pragma library

// The single table of file icons: what a file is, its glyph and the theme color (a Config
// property) it takes. Glyphs are the solid Material Design ones of JetBrainsMono Nerd Font.
// Nothing here reads a file: the answer comes from the name and the MIME type alone.

const styles = {
    // Folders and places: the solid glyphs of Files
    folder:       ["󰉋", "accent"],
    folderOpen:   ["󰝰", "accent"],
    home:         ["󰋜", "text"],
    desktop:      ["󰍹", "text"],
    downloads:    ["󰇚", "text"],
    favorite:     ["󰓎", "text"],
    disk:         ["󰋊", "text"],
    cloud:        ["󰅟", "text"],
    // States
    locked:       ["󰌾", "textSecondary"],
    broken:       ["󰌸", "danger"],
    // Files: one solid sheet with a pictogram. The font has no such sheet for archives and
    // PDF: the third field names what FileIcon.qml cuts into the blank one.
    archive:      ["󰈔", "archive", "zipper"],
    pdf:          ["󰈔", "pdf", "PDF"],
    csv:          ["󰈘", "success"],
    spreadsheet:  ["󰈛", "success"],
    data:         ["󰱾", "success"],
    document:     ["󰈙", "text"],
    latex:        ["󰠞", "text"],
    quarto:       ["󰈕", "text"],
    presentation: ["󰈧", "text"],
    code:         ["󰈮", "code"],
    image:        ["󰈟", "image"],
    audio:        ["󰈣", "audio"],
    video:        ["󰈫", "video"],
    certificate:  ["󱆆", "certificate"],
    executable:   ["󱁻", "text"],
    unknown:      ["󰈔", "textSecondary"]
};
const linkBadge = "";

function table(groups) {
    const map = Object.create(null);
    for (const type in groups)
        for (const key of groups[type].split(" "))
            map[key] = type;
    return map;
}

const extensions = table({
    archive: "zip tar gz tgz bz2 tbz tbz2 xz txz zst tzst lz lz4 lzma 7z rar cab iso deb rpm jar "
        + "tar.gz tar.bz2 tar.xz tar.zst",
    pdf: "pdf",
    csv: "csv tsv",
    spreadsheet: "xls xlsx xlsm ods",
    data: "parquet feather arrow h5 hdf5 db sqlite sqlite3 dta sav rds rdata",
    document: "txt md markdown rst org doc docx odt rtf log",
    latex: "tex sty cls bib bst ltx dtx aux toc synctex.gz",
    quarto: "qmd rmd",
    presentation: "ppt pptx odp key",
    code: "py pyi ipynb r jl c h cc cpp hpp cs java kt rs go rb php pl lua swift scala hs ml js mjs cjs "
        + "ts tsx jsx qml html htm css scss xml json jsonl yaml yml toml ini conf cfg sql sh bash zsh "
        + "fish ps1 bat vim el nix cmake diff patch",
    image: "png jpg jpeg gif bmp tif tiff webp svg heic avif ico xcf psd eps",
    audio: "mp3 flac wav ogg oga opus m4a aac wma mid midi",
    video: "mp4 mkv webm avi mov wmv flv m4v mpg mpeg ogv",
    certificate: "pem crt cer der csr p12 pfx asc gpg pgp sig pub",
    executable: "exe msi appimage bin run out elf so dll com"
});

// Names that say what they are without an extension.
const names = table({
    code: "makefile dockerfile containerfile pkgbuild rakefile gemfile .bashrc .zshrc .profile "
        + ".gitignore .gitattributes .editorconfig .env",
    document: "readme license licence copying authors changelog todo notice"
});

const mimes = table({
    archive: "application/zip application/gzip application/x-tar application/x-compressed-tar "
        + "application/x-bzip2 application/x-xz application/zstd application/x-7z-compressed "
        + "application/vnd.rar application/x-rar-compressed application/java-archive",
    pdf: "application/pdf",
    csv: "text/csv text/tab-separated-values",
    spreadsheet: "application/vnd.ms-excel application/vnd.oasis.opendocument.spreadsheet "
        + "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    data: "application/vnd.sqlite3 application/vnd.apache.parquet",
    document: "text/markdown text/x-markdown application/rtf application/msword "
        + "application/vnd.oasis.opendocument.text "
        + "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    latex: "text/x-tex application/x-tex text/x-bibtex",
    presentation: "application/vnd.ms-powerpoint application/vnd.oasis.opendocument.presentation "
        + "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    code: "application/json application/xml application/javascript application/x-shellscript "
        + "application/x-yaml application/toml application/sql text/html text/css text/xml "
        + "text/javascript",
    certificate: "application/pkix-cert application/x-x509-ca-cert application/x-pem-file "
        + "application/x-pkcs12 application/pgp-signature application/pgp-keys",
    executable: "application/x-executable application/x-pie-executable application/x-sharedlib "
        + "application/x-msdownload application/vnd.appimage"
});

// These say too little to overrule an extension.
const vague = table({ unknown: "application/octet-stream", document: "text/plain" });

function fromName(name) {
    const lower = String(name).toLowerCase();
    if (names[lower])
        return names[lower];
    const parts = lower.split(".");
    // A leading dot hides a file: it does not start an extension.
    if (parts[0] === "")
        parts.splice(0, 2, "." + parts[1]);
    if (parts.length > 2) {
        const compound = extensions[parts.slice(-2).join(".")];
        if (compound)
            return compound;
    }
    return parts.length > 1 ? extensions[parts[parts.length - 1]] || "" : "";
}

function fromMime(mime) {
    if (mimes[mime])
        return mimes[mime];
    const family = mime.split("/")[0];
    if (family === "image" || family === "audio" || family === "video")
        return family;
    return mime.startsWith("text/x-") ? "code" : "";
}

// `kind` is "file" or the name of a style that needs no detection: folder, home, disk...
function typeOf(name, mime, kind) {
    if (kind && kind !== "file")
        return styles[kind] ? kind : "unknown";
    const type = String(mime || "").toLowerCase().split(";")[0].trim();
    if (!type || vague[type])
        return fromName(name) || (vague[type] === "document" ? "document" : "unknown");
    return fromMime(type) || fromName(name) || "unknown";
}

// What dotfiles-archive mounts and Files enters like a folder: a name, or a path crossing one.
const mountable = /\.(zip|tar|tar\.[a-z0-9]+|tgz|tbz2?|txz|tzst|7z|rar)(\/|$)/i;

function formatSize(bytes) {
    const units = ["B", "KB", "MB", "GB", "TB"];
    let value = bytes, unit = 0;
    while (value >= 1000 && unit < units.length - 1) {
        value /= 1000;
        unit++;
    }
    return (unit ? value.toFixed(1) : value) + " " + units[unit];
}
