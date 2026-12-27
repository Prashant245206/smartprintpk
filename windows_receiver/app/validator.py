"""Fast file validation and sanitization for print-ready uploads.

The Windows receiver only accepts print-ready PDF, JPG/JPEG, and PNG files.
All document editing, conversion (e.g. DOCX -> PDF), merging, and cropping
are performed on the mobile device.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Optional

from PIL import Image

ALLOWED_EXTENSIONS = {".pdf", ".jpg", ".jpeg", ".png"}
PDF_MAGIC = b"%PDF-"
JPEG_MAGIC = b"\xff\xd8\xff"
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"

_SAFE_NAME_RE = re.compile(r"[^A-Za-z0-9._ -]+")


class ValidationError(ValueError):
    """Raised when an uploaded file fails validation."""


def sanitize_filename(raw_name: Optional[str]) -> str:
    if not raw_name:
        return "document.pdf"
    base = Path(raw_name.replace("\\", "/")).name
    cleaned = _SAFE_NAME_RE.sub("_", base).strip(" ._")
    if not cleaned:
        cleaned = "document.pdf"
    return cleaned[:120]


def detect_file_type(header: bytes, filename: str) -> str:
    ext = Path(filename).suffix.lower()
    if header.startswith(PDF_MAGIC):
        if ext not in ("", ".pdf"):
            raise ValidationError("File extension does not match PDF content.")
        return "pdf"
    if header.startswith(JPEG_MAGIC):
        if ext not in ("", ".jpg", ".jpeg"):
            raise ValidationError("File extension does not match JPEG content.")
        return "jpg"
    if header.startswith(PNG_MAGIC):
        if ext not in ("", ".png"):
            raise ValidationError("File extension does not match PNG content.")
        return "png"
    raise ValidationError(
        "Unsupported or corrupted file. SmartPrint Windows Receiver accepts only valid PDF, JPG, or PNG files."
    )


def validate_saved_file(path: Path, file_type: str) -> int:
    """Validate file integrity and return total page count (1 for images)."""
    if not path.exists() or path.stat().st_size == 0:
        raise ValidationError("Uploaded file is empty.")

    if file_type == "pdf":
        import pypdfium2 as pdfium

        doc = None
        try:
            doc = pdfium.PdfDocument(str(path))
            page_count = len(doc)
            if page_count <= 0:
                raise ValidationError("PDF contains no pages.")
            return page_count
        except ValidationError:
            raise
        except Exception as exc:
            raise ValidationError(f"Invalid or password-protected PDF: {exc}") from exc
        finally:
            if doc is not None:
                try:
                    doc.close()
                except Exception:
                    pass

    if file_type in ("jpg", "png"):
        try:
            with Image.open(path) as img:
                img.verify()
            return 1
        except Exception as exc:
            raise ValidationError(f"Invalid image file: {exc}") from exc

    raise ValidationError(f"Unsupported file type: {file_type}")


def parse_page_range(page_range: Optional[str], total_pages: int) -> list[int]:
    """Parse 1-based page range string like '1-3,5,7-' into 0-based page indices."""
    if total_pages <= 0:
        return []
    if not page_range or not page_range.strip() or page_range.strip().lower() == "all":
        return list(range(total_pages))

    selected: list[int] = []
    seen: set[int] = set()
    parts = [p.strip() for p in page_range.split(",") if p.strip()]
    if not parts:
        raise ValidationError("Page range is empty.")

    for part in parts:
        if "-" in part:
            bounds = part.split("-", 1)
            start_s, end_s = bounds[0].strip(), bounds[1].strip()
            try:
                start = int(start_s) if start_s else 1
                end = int(end_s) if end_s else total_pages
            except ValueError as exc:
                raise ValidationError(f"Invalid page range segment: '{part}'") from exc
            if start < 1 or end < start:
                raise ValidationError(f"Invalid page range bounds: '{part}'")
            end = min(end, total_pages)
            for p in range(start, end + 1):
                idx = p - 1
                if idx not in seen:
                    seen.add(idx)
                    selected.append(idx)
        else:
            try:
                p = int(part)
            except ValueError as exc:
                raise ValidationError(f"Invalid page number: '{part}'") from exc
            if p < 1 or p > total_pages:
                raise ValidationError(f"Page {p} out of range (document has {total_pages} pages).")
            idx = p - 1
            if idx not in seen:
                seen.add(idx)
                selected.append(idx)

    if not selected:
        raise ValidationError("Page range selected zero valid pages.")
    return selected
