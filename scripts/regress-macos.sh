#!/bin/bash
# Headless regression checks for the macOS packaging and conversion defects.
# Usage: scripts/regress-macos.sh
# Needs a built dist/Yuzu.app (scripts/build.sh) and compiled build/bin/yuzuctl.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=dist/Yuzu.app
BIN="$APP/Contents/MacOS/Yuzu"
[ -x "$BIN" ] || { echo "missing $APP; run scripts/build.sh first"; exit 1; }
if [ ! -x build/bin/yuzuctl ]; then
  mkdir -p build/bin
  swiftc -O scripts/yuzuctl.swift -o build/bin/yuzuctl
fi
CTL=build/bin/yuzuctl
WORKDIR=$(mktemp -d "${TMPDIR:-/tmp}/yuzu-regress.XXXXXX")
JOB="$TMPDIR/yuzu-last-job.txt"
PASS=0
FAIL=0

ok() { echo "PASS $1"; PASS=$((PASS + 1)); }
bad() { echo "FAIL $1"; FAIL=$((FAIL + 1)); }

cleanup() {
  "$CTL" quit >/dev/null 2>&1 || true
  pkill -f "$BIN" >/dev/null 2>&1 || true
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

python3 - "$WORKDIR" <<'PY'
import struct, zlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
w = h = 16
def chunk(tag, data):
    return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff)
raw = b''.join(b'\x00' + bytes([30, 140, 200] * w) for _ in range(h))
ihdr = struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)
(root / 'tiny.png').write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))
(root / 'tiny.svg').write_text('<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#1e8cc8"/></svg>')
PY
sips -s format heic "$WORKDIR/tiny.png" --out "$WORKDIR/tiny.heic" >/dev/null
sips -s format bmp "$WORKDIR/tiny.png" --out "$WORKDIR/tiny.bmp" >/dev/null
sips -s format gif "$WORKDIR/tiny.png" --out "$WORKDIR/tiny.gif" >/dev/null
sips -s format tiff "$WORKDIR/tiny.png" --out "$WORKDIR/tiny.tiff" >/dev/null

# Checksum helper: a hash-only file must fail, a shasum-formatted file must pass.
echo "deadbeef" > "$WORKDIR/bad.sha256"
if shasum -a 256 -c "$WORKDIR/bad.sha256" >/dev/null 2>&1; then bad "hash-only checksum rejected"; else ok "hash-only checksum rejected"; fi
( cd "$WORKDIR" && shasum -a 256 tiny.png > tiny.png.sha256 && shasum -a 256 -c tiny.png.sha256 >/dev/null ) && ok "filename checksum accepted" || bad "filename checksum accepted"

wait_job() {
  local i=0
  while [ $i -lt 80 ]; do
    if [ -f "$JOB" ]; then return 0; fi
    sleep 0.25
    i=$((i + 1))
  done
  return 1
}

convert() {
  local file=$1 option=$2
  rm -f "$JOB"
  "$CTL" convert file="$file" option="$option" quiet=1 >/dev/null
  wait_job || { echo "timeout $file $option"; return 1; }
  cat "$JOB"
}

# Hooks stay off without -YuzuDebugHooks YES.
pkill -f "$BIN" >/dev/null 2>&1 || true
rm -f "$JOB"
"$BIN" >/dev/null 2>&1 &
sleep 1
"$CTL" convert file="$WORKDIR/tiny.png" option=convert.jpeg quiet=1 >/dev/null || true
sleep 1
if [ -f "$JOB" ] || [ -f "$WORKDIR/tiny.jpg" ]; then bad "hooks off without flag"; else ok "hooks off without flag"; fi
pkill -f "$BIN" >/dev/null 2>&1 || true
sleep 0.5

"$BIN" -YuzuDebugHooks YES >/dev/null 2>&1 &
sleep 1.5

# Malformed tooljob must not crash the app.
rm -f "$JOB"
"$CTL" tooljob file="$WORKDIR/tiny.png" tool=trim >/dev/null
if wait_job && grep -q '^ERR ' "$JOB" && pgrep -f "$BIN" >/dev/null; then
  ok "malformed tooljob rejected"
else
  bad "malformed tooljob rejected"
fi

# PNG to JPEG leaves the input hash unchanged.
INHASH=$(shasum -a 256 "$WORKDIR/tiny.png" | awk '{print $1}')
OUT=$(convert "$WORKDIR/tiny.png" convert.jpeg || true)
echo "$OUT" | grep -q '^OK ' && [ -f "$WORKDIR/tiny.jpg" ] && ok "png to jpeg" || bad "png to jpeg ($OUT)"
AFTER=$(shasum -a 256 "$WORKDIR/tiny.png" | awk '{print $1}')
[ "$INHASH" = "$AFTER" ] && ok "png hash unchanged" || bad "png hash unchanged"

# SVG rasterizes and converts.
OUT=$(convert "$WORKDIR/tiny.svg" convert.jpeg || true)
if echo "$OUT" | grep -q '^OK ' && [ -s "$WORKDIR/tiny.jpg" ]; then ok "svg to jpeg"; else bad "svg to jpeg ($OUT)"; fi

for src in tiny.heic tiny.bmp tiny.gif tiny.tiff; do
  OUT=$(convert "$WORKDIR/$src" convert.webp || true)
  dest="$WORKDIR/${src%.*}.webp"
  if echo "$OUT" | grep -q '^OK ' && [ -s "$dest" ]; then ok "$src to webp"; else bad "$src to webp ($OUT)"; fi
done

# Archive pack/extract with a dash-prefixed name and a hidden file.
PACK="$WORKDIR/pack"
mkdir -p "$PACK"
printf 'dash\n' > "$PACK/-dash.txt"
printf 'hid\n' > "$PACK/.secret"
printf 'vis\n' > "$PACK/visible.txt"
printf 'junk\n' > "$PACK/.DS_Store"
OUT=$(convert "$PACK" file.zip || true)
if echo "$OUT" | grep -q '^OK ' && unzip -Z1 "$WORKDIR/pack.zip" | grep -q -- '-dash.txt' && unzip -Z1 "$WORKDIR/pack.zip" | grep -q '.secret'; then
  ok "folder zip keeps dash and hidden names"
else
  bad "folder zip keeps dash and hidden names ($OUT)"
fi

# Build a zip whose payload names start with '-' and include a hidden file, then repack to tar.
STAGE="$WORKDIR/stage"
mkdir -p "$STAGE"
printf 'dash\n' > "$STAGE/-dash.txt"
printf 'hid\n' > "$STAGE/.secret"
printf 'vis\n' > "$STAGE/visible.txt"
( cd "$STAGE" && zip -qry "$WORKDIR/odd.zip" -x '*.DS_Store' -- -dash.txt .secret visible.txt )
OUT=$(convert "$WORKDIR/odd.zip" file.tar || true)
if echo "$OUT" | grep -q '^OK ' && tar -tf "$WORKDIR/odd.tar" | grep -q -- '-dash.txt' && tar -tf "$WORKDIR/odd.tar" | grep -q '.secret'; then
  ok "repack keeps dash and hidden names"
else
  bad "repack keeps dash and hidden names ($OUT)"
fi

# Output reservations must disappear after a conversion, and a second convert must reuse the name.
if [ ! -e "$WORKDIR/.yuzu-reserve-tiny.jpg" ]; then ok "reservation released after jpeg"; else bad "reservation released after jpeg"; fi
rm -f "$WORKDIR/tiny.jpg"
OUT=$(convert "$WORKDIR/tiny.png" convert.jpeg || true)
if echo "$OUT" | grep -q "OK $WORKDIR/tiny.jpg"; then
  ok "reconvert reuses original name"
else
  bad "reconvert reuses original name ($OUT)"
fi

# Markdown quotes survive HTML export, and HTML keeps the example link.
cp "$(dirname "$0")/../TestFiles/formats/doc-md.md" "$WORKDIR/note.md" 2>/dev/null || cat > "$WORKDIR/note.md" <<'MD'
# Notes

> Picked in late autumn.

See [the reference](https://example.com/yuzu).
MD
OUT=$(convert "$WORKDIR/note.md" file.html || true)
if echo "$OUT" | grep -q '^OK ' && grep -q '<blockquote>' "$WORKDIR/note.html" && grep -q 'https://example.com/yuzu' "$WORKDIR/note.html"; then
  ok "markdown html keeps quote and link"
else
  bad "markdown html keeps quote and link ($OUT)"
fi
OUT=$(convert "$WORKDIR/note.md" file.docx || true)
if echo "$OUT" | grep -q '^OK ' && unzip -p "$WORKDIR/note.docx" word/_rels/document.xml.rels | grep -q 'https://example.com/yuzu'; then
  ok "markdown docx keeps link"
else
  bad "markdown docx keeps link ($OUT)"
fi

# Spreadsheets convert with LibreOffice hidden.
"$CTL" quit >/dev/null 2>&1 || true
pkill -f "$BIN" >/dev/null 2>&1 || true
sleep 0.5
"$BIN" -YuzuDebugHooks YES -debug.hideTools soffice >/dev/null 2>&1 &
sleep 1.5
printf 'fruit,origin,price\nyuzu,Kochi,4.50\n' > "$WORKDIR/table.csv"
OUT=$(convert "$WORKDIR/table.csv" file.xlsx || true)
if echo "$OUT" | grep -q '^OK ' && unzip -Z1 "$WORKDIR/table.xlsx" | grep -q 'xl/workbook.xml'; then
  ok "csv to xlsx without libreoffice"
else
  bad "csv to xlsx without libreoffice ($OUT)"
fi
OUT=$(convert "$WORKDIR/table.xlsx" file.csv || true)
CSVOUT=$(echo "$OUT" | sed -n 's/^OK //p' | head -1)
if echo "$OUT" | grep -q '^OK ' && [ -n "$CSVOUT" ] && grep -q 'yuzu' "$CSVOUT" && grep -q 'Kochi' "$CSVOUT"; then
  ok "xlsx to csv without libreoffice"
else
  bad "xlsx to csv without libreoffice ($OUT)"
fi
OUT=$(convert "$WORKDIR/table.csv" file.pdf || true)
PDFTEXT=$(swift -e 'import PDFKit; print(PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))?.string ?? "")' "$WORKDIR/table.pdf" 2>/dev/null || true)
if echo "$OUT" | grep -q '^OK ' && echo "$PDFTEXT" | grep -q 'yuzu'; then ok "csv to pdf without libreoffice"; else bad "csv to pdf without libreoffice ($OUT $PDFTEXT)"; fi

if [ -f "$(dirname "$0")/../TestFiles/formats/doc-doc.doc" ]; then
  cp "$(dirname "$0")/../TestFiles/formats/doc-doc.doc" "$WORKDIR/legacy.doc"
  OUT=$(convert "$WORKDIR/legacy.doc" file.docx || true)
  if echo "$OUT" | grep -q '^OK ' && unzip -Z1 "$WORKDIR/legacy.docx" | grep -q 'word/document.xml'; then
    ok "doc to docx without libreoffice"
  else
    bad "doc to docx without libreoffice ($OUT)"
  fi
fi

if [ -f "$(dirname "$0")/../TestFiles/formats/deck-pptx.pptx" ]; then
  cp "$(dirname "$0")/../TestFiles/formats/deck-pptx.pptx" "$WORKDIR/deck.pptx"
  OUT=$(convert "$WORKDIR/deck.pptx" file.pdf || true)
  if echo "$OUT" | grep -q '^OK ' && [ -s "$WORKDIR/deck.pdf" ]; then ok "pptx to pdf without libreoffice"; else bad "pptx to pdf without libreoffice ($OUT)"; fi
fi

if [ ! -e "$WORKDIR/.yuzu-reserve-table.xlsx" ] && [ ! -e "$WORKDIR/.yuzu-reserve-table.pdf" ]; then
  ok "office reservations released"
else
  bad "office reservations released"
fi

echo "regress: $PASS pass, $FAIL fail"
[ "$FAIL" -eq 0 ]
