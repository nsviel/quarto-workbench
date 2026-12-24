"""Bounded local PDF preparation shared by preview and both providers."""

import base64
import csv
from dataclasses import dataclass
import hashlib
import io
import json
import math
from pathlib import Path
import re
import time
import xml.etree.ElementTree as ET

from assistant_protocol import RequestError
from assistant_sandbox import bounded_command, isolation, runtime_libraries
from document_common import TEXT_BYTES, document_digest

MAX_PDF_PAGES = 500
BATCH_PAGES = 12
IMAGE_PAGES = 6
IMAGE_BYTES = 5 * 1024 * 1024
XML_NS = "{http://www.w3.org/1999/xhtml}"
POPPLER = ("pdfinfo", "pdftotext", "pdfimages", "pdftoppm")


def page_selection(value, total, limit):
    if not isinstance(value, str) or len(value) > 160:
        raise RequestError("Use page numbers or ranges, for example 2,4-6.")
    selected = set()
    for piece in value.split(","):
        match = re.fullmatch(r"\s*([0-9]{1,3})(?:\s*-\s*([0-9]{1,3}))?\s*", piece)
        if not match:
            raise RequestError("Use page numbers or ranges, for example 2,4-6.")
        first, last = int(match[1]), int(match[2] or match[1])
        if not 1 <= first <= last <= total:
            raise RequestError(f"Choose pages between 1 and {total}.")
        selected.update(range(first, last + 1))
        if len(selected) > limit:
            raise RequestError(f"Choose at most {limit} pages for this selection.")
    return sorted(selected)


class PdfTools:
    def __init__(self):
        self.base = isolation()
        self.deadline = time.monotonic() + 75
        self.commands = {}
        self.tessdata = next((path for path in (
            Path("/usr/share/tessdata"), *Path("/usr/share/tesseract-ocr").glob("*/tessdata")
        ) if all((path / f"{language}.traineddata").is_file() for language in ("fra", "eng"))), None)

    def command(self, tool):
        if tool not in self.commands:
            executable = f"/usr/bin/{tool}"
            if not Path(executable).is_file():
                raise RequestError(f"Install {tool} to prepare this PDF.")
            paths = [executable]
            if tool in POPPLER:
                paths.extend(["/usr/share/poppler", "/etc/fonts", "/usr/share/fontconfig",
                              "/usr/share/fonts"])
            else:
                if self.tessdata is None:
                    raise RequestError("Install Tesseract French and English language data, or select page images only.")
                paths.extend(str(self.tessdata / f"{lang}.traineddata") for lang in ("fra", "eng"))
            mounts = [part for path in paths if Path(path).exists() for part in ("--ro-bind", path, path)]
            self.commands[tool] = (self.base + mounts + runtime_libraries([executable])
                                   + ["--setenv", "OMP_THREAD_LIMIT", "1", "--", executable])
        return self.commands[tool]

    def run(self, tool, args, data, *, page=None, cap=2 * 1024 * 1024, timeout=10):
        label = f"{tool} on page {page}" if page else tool
        remaining = self.deadline - time.monotonic()
        if remaining <= 0:
            raise RequestError("Local PDF preparation timed out. Select fewer pages.")
        return bounded_command(
            self.command(tool) + args, data, cap=cap, timeout=min(remaining, timeout),
            label=label, recovery="Select fewer or simpler pages.",
            password_error="This PDF requires a password. Select an unlocked copy.")


def native_layout(raw):
    try:
        page = ET.fromstring(raw).find(f".//{XML_NS}page")
        dimensions = (float(page.attrib["width"]), float(page.attrib["height"]))
        if any(not math.isfinite(number) or number <= 0 for number in dimensions):
            raise ValueError("Invalid page dimensions")
        lines, boxes, line_boxes = [], [], []
        for line in page.iter(f"{XML_NS}line"):
            words = []
            for word in line.findall(f"{XML_NS}word"):
                if word.text and word.text.strip():
                    words.append(word.text)
                    box = tuple(float(word.attrib[key]) / dimensions[i % 2]
                                for i, key in enumerate(("xMin", "yMin", "xMax", "yMax")))
                    if not all(math.isfinite(value) for value in box):
                        raise ValueError("Invalid word position")
                    boxes.append(tuple(max(0., min(1., value)) for value in box))
            if words:
                lines.append(" ".join(words))
                line_boxes.append(boxes[-len(words):])
        return "\n".join(lines), boxes, line_boxes, dimensions
    except (ET.ParseError, AttributeError, KeyError, ValueError, ZeroDivisionError):
        raise RequestError("Poppler returned an invalid page layout.") from None


def image_coverage(raw, dimensions):
    area = 0
    for line in raw.decode("ascii", "replace").splitlines()[2:]:
        fields = line.split()
        if len(fields) >= 14 and fields[2] == "image":
            try:
                width, height = (int(value) for value in fields[3:5])
                x_ppi, y_ppi = (int(value) for value in fields[12:14])
                area += 72**2 * width * height / (max(1, x_ppi) * max(1, y_ppi))
            except ValueError:
                continue
    return area / (dimensions[0] * dimensions[1])


def recognized_text(raw, native_boxes):
    lines, line_boxes, ocr_boxes = {}, {}, []
    rows = csv.DictReader(io.StringIO(raw.decode("utf-8", "replace")), delimiter="\t",
                          quoting=csv.QUOTE_NONE)
    if not rows.fieldnames or rows.fieldnames[-1] != "text":
        raise ValueError("Missing TSV header")
    width = height = 0
    uncertain = False
    for row in rows:
        if row["level"] == "1":
            width, height = int(row["width"]), int(row["height"])
        if row["level"] != "5" or not row["text"] or not row["text"].strip():
            continue
        left, top = int(row["left"]), int(row["top"])
        right, bottom = left + int(row["width"]), top + int(row["height"])
        box = (left / width, top / height, right / width, bottom / height)
        x, y = (box[0] + box[2]) / 2, (box[1] + box[3]) / 2
        # A word whose center is already covered by native text is not a new OCR region.
        if any(left - .002 <= x <= right + .002 and top - .003 <= y <= bottom + .003
               for left, top, right, bottom in native_boxes):
            continue
        line = tuple(row[key] for key in ("block_num", "par_num", "line_num"))
        lines.setdefault(line, []).append(row["text"])
        line_boxes.setdefault(line, []).append(box)
        ocr_boxes.append(box)
        uncertain |= float(row["conf"]) < 60
    return "\n".join(" ".join(words) for words in lines.values()), ocr_boxes, list(line_boxes.values()), uncertain


def spatial_text(lines, text):
    spans = []
    for line in lines:
        ordered = sorted(line)
        if any(right[0] - left[2] > .035 for left, right in zip(ordered, ordered[1:])):
            return True
        spans.append((ordered[0][0], min(box[1] for box in ordered),
                      max(box[2] for box in ordered), max(box[3] for box in ordered)))
    spans.sort(key=lambda box: box[1])
    for i, (left, top, right, bottom) in enumerate(spans):
        for other_left, other_top, other_right, _ in spans[i + 1:]:
            if other_top > bottom:
                break
            if other_left > right + .025 or left > other_right + .025:
                return True
    return re.search(r"[=∑∫√∞≈≤≥±∏∂≠×÷]|\b[A-Za-z]\s*[/^]\s*[A-Za-z0-9]\b", text) is not None


def residual_graphics(raw, boxes):
    """Look for visible marks that word coordinates cannot account for."""
    header = re.match(rb"^P5\s+(\d+)\s+(\d+)\s+255\s", raw)
    if not header:
        raise RequestError("Poppler returned an invalid layout image.")
    width, height = int(header[1]), int(header[2])
    if not (0 < width <= 600 and 0 < height <= 600) or len(raw) != header.end() + width * height:
        raise RequestError("Poppler returned invalid layout image dimensions.")
    pixels = bytearray(raw[header.end():])
    for left, top, right, bottom in boxes:
        x0, x1 = max(0, int(left * width) - 2), min(width, int(right * width) + 3)
        y0, y1 = max(0, int(top * height) - 2), min(height, int(bottom * height) + 3)
        if x1 <= x0 or y1 <= y0:
            continue
        white = b"\xff" * (x1 - x0)
        for row in range(y0, y1):
            start = row * width + x0
            pixels[start:start + len(white)] = white
    return sum(value < 205 for value in pixels) >= max(18, width * height // 4000)


def render_image(tools, data, page, *, compact=False):
    args = ["-f", str(page), "-l", str(page), "-singlefile", "-jpeg", "-scale-to",
            "1200" if compact else "1600"]
    if not compact:
        args += ["-jpegopt", "quality=90"]
    image = tools.run("pdftoppm", args + ["-"], data, page=page, cap=IMAGE_BYTES)
    if not image.startswith(b"\xff\xd8"):
        raise RequestError(f"Could not render a preview image for page {page}.")
    return image


def extract_page(tools, data, number, span, text_budget, detect_layout, form):
    page = {"page": number}
    raw = tools.run("pdftotext", span + ["-bbox-layout", "-", "-"], data, page=number)
    native, boxes, lines, dimensions = native_layout(raw)
    page["nativeText"] = native
    if len(native.encode("utf-8")) > text_budget or len(boxes) > 6000:
        raise RequestError(f"Native text on page {number} exceeds the local text budget.")
    raster = not native or image_coverage(
        tools.run("pdfimages", span + ["-list", "-"], data, page=number), dimensions
    ) >= .05
    uncertain = False
    if raster:
        try:
            scan = tools.run("pdftoppm", span + ["-singlefile", "-scale-to", "2500", "-png", "-"],
                             data, page=number, cap=20 * 1024 * 1024)
            tsv = tools.run("tesseract", ["stdin", "stdout", "-l", "fra+eng", "--psm", "3",
                                         "-c", "tessedit_create_tsv=1"], scan, page=number, timeout=15)
            try:
                page["ocrText"], ocr_boxes, ocr_lines, uncertain = recognized_text(tsv, boxes)
            except (KeyError, ValueError, TypeError, ZeroDivisionError):
                raise RequestError(f"Tesseract returned invalid text coordinates on page {number}.") from None
            boxes.extend(ocr_boxes)
            lines.extend(ocr_lines)
        except RequestError as error:
            if not detect_layout:
                raise
            page["notice"] = str(error)
            return page, "extractionFallback"
    if not detect_layout:
        return page, ""
    if form or uncertain or spatial_text(lines, native + "\n" + page.get("ocrText", "")):
        return page, "layout"
    layout = tools.run("pdftoppm", span + ["-singlefile", "-scale-to", "600", "-gray", "-"],
                       data, page=number, cap=400_000)
    return page, "layout" if residual_graphics(layout, boxes) else ""


@dataclass
class PreparedPdf:
    pages: list
    images: dict
    digest: str


def inspect_pdf(data, options):
    if not data.startswith(b"%PDF-"):
        raise RequestError("Choose a valid PDF.")
    options = {} if options is None else options
    if not isinstance(options, dict) or any(type(options.get(key, True)) is not bool
                                            for key in ("text", "auto")):
        raise RequestError("Invalid PDF selection.")
    tools = PdfTools()
    info = tools.run("pdfinfo", ["-"], data, cap=65536, timeout=5)
    match = re.search(rb"^Pages:\s+(\d+)$", info, re.MULTILINE)
    if not match or not 1 <= int(match[1]) <= MAX_PDF_PAGES:
        raise RequestError(f"Choose a PDF with between 1 and {MAX_PDF_PAGES} pages.")
    total = int(match[1])
    form = re.search(rb"^Form:\s+(?:AcroForm|XFA)\b", info, re.MULTILINE) is not None
    return tools, total, form


def page_content(tools, data, number, *, include_text, auto_visual, form, image_reason):
    page = {"page": number}
    span = ["-f", str(number), "-l", str(number)]
    if include_text:
        try:
            page, detected = extract_page(tools, data, number, span, TEXT_BYTES,
                                          auto_visual and not image_reason, form)
            image_reason = image_reason or detected
            if len(json.dumps(page, ensure_ascii=False).encode("utf-8")) > TEXT_BYTES - 1024:
                raise RequestError(f"Extracted text on page {number} exceeds the local text budget.")
        except RequestError as error:
            if not auto_visual and not image_reason:
                raise
            page = {"page": number, "notice": str(error)}
            image_reason = image_reason or "extractionFallback"
        if not page.get("nativeText") and not page.get("ocrText") and not image_reason:
            page["notice"] = "No local text found. Select this page as an image to interpret visible content."
    return page, image_reason


def prepare_pdf(data, options=None, *, preview=False):
    options = {} if options is None else options
    tools, total, form = inspect_pdf(data, options)
    ranges = options.get("pages", "")
    if ranges == "" and total > BATCH_PAGES:
        if preview:
            return {"total": total, "limit": BATCH_PAGES}
        raise RequestError(f"This PDF has {total} pages. Open Review PDF and choose up to {BATCH_PAGES} pages per message.")
    pages = page_selection(ranges, total, BATCH_PAGES) if ranges != "" else range(1, total + 1)
    image_ranges = options.get("images", "")
    visual = page_selection(image_ranges, total, IMAGE_PAGES) if image_ranges != "" else []
    if not set(visual).issubset(pages):
        raise RequestError("Image pages must be included in the selected page ranges.")
    include_text = options.get("text", True)
    auto_visual = options.get("auto", True)
    if not include_text:
        if len(pages) > IMAGE_PAGES:
            raise RequestError(f"Choose at most {IMAGE_PAGES} pages in images-only mode.")
        if visual and set(visual) != set(pages):
            raise RequestError("In images-only mode, the image pages must match the selected pages.")
        visual = pages
    results, images = [], {}
    text_size = image_size = 0
    compact_images = False
    for number in pages:
        page, image_reason = page_content(tools, data, number, include_text=include_text,
                                          auto_visual=auto_visual, form=form,
                                          image_reason="selected" if number in visual else "")
        if image_reason:
            if len(images) >= IMAGE_PAGES:
                raise RequestError(f"Page {number} also needs an image. Choose a smaller range with "
                                   f"at most {IMAGE_PAGES} visual pages per message.")
            page["imageReason"] = image_reason
            images[number] = render_image(tools, data, number, compact=compact_images)
            image_size += len(images[number])
        results.append(page)
        text_size += len(json.dumps(page, ensure_ascii=False).encode("utf-8"))
        if text_size > TEXT_BYTES:
            raise RequestError("Selected PDF text is too large. Send a smaller page range.")
        if image_size > IMAGE_BYTES:
            if not compact_images:
                compact_images = True
                images = {page: render_image(tools, data, page, compact=True) for page in images}
                image_size = sum(map(len, images.values()))
            if image_size > IMAGE_BYTES:
                raise RequestError("Selected PDF images are too large. Send a smaller page range.")
    if not preview and not images and not any(p.get("nativeText") or p.get("ocrText") for p in results):
        raise RequestError("No local PDF text found. Review the PDF and select the needed pages as images.")
    digest = document_digest(data, results)
    for number, image in images.items():
        digest.update(number.to_bytes(2, "big") + hashlib.sha256(image).digest())
    if preview:
        return {"total": total, "limit": BATCH_PAGES, "pages": results, "digest": digest.hexdigest(),
                "images": {number: "data:image/jpeg;base64," + base64.b64encode(image).decode("ascii")
                           for number, image in images.items()}}
    return PreparedPdf(results, images, digest.hexdigest())


def pdf_batches(data):
    tools, total, form = inspect_pdf(data, {})
    pages, images = [], {}
    text_size = image_size = 0
    # Provider calls can run between yields. Keep the local deadline per page.
    for number in range(1, total + 1):
        tools.deadline = time.monotonic() + 40
        page, reason = page_content(tools, data, number, include_text=True,
                                    auto_visual=True, form=form, image_reason="")
        image = b""
        if reason:
            page["imageReason"] = reason
            image = render_image(tools, data, number)
        size = len(json.dumps(page, ensure_ascii=False).encode()) + 2
        if pages and (len(pages) == BATCH_PAGES or text_size + size > TEXT_BYTES - 512
                      or (image and len(images) == IMAGE_PAGES)
                      or image_size + len(image) > IMAGE_BYTES):
            yield PreparedPdf(pages, images, "")
            pages, images = [], {}
            text_size = image_size = 0
        pages.append(page)
        text_size += size
        if image:
            images[number] = image
            image_size += len(image)
    if pages:
        yield PreparedPdf(pages, images, "")
