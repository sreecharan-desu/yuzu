#!/usr/bin/env bash
# End-to-end checks against a built yuzu binary: scripts/e2e-linux.sh <path-to-yuzu>
# Needs only subtitles, csv, markdown and zip support; no ffmpeg or LibreOffice.
set -u

bin=$(readlink -f "${1:?usage: e2e-linux.sh <path-to-yuzu>}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1

failed=0
check() { # check "name" command...
  local name=$1
  shift
  if "$@" >/dev/null 2>&1; then echo "ok   $name"; else echo "FAIL $name"; failed=1; fi
}
exits() { # exits <code> command...
  local want=$1
  shift
  "$@"
  [ $? -eq "$want" ]
}

printf '1\n00:00:01,000 --> 00:00:02,000\nhello\n' > 'two words.srt'
printf 'name,note\nada,"x,y"\n' > t.csv
printf '# Title\n\nbody\n' > n.md

check "version" sh -c '"$0" --version | grep -q "^yuzu "' "$bin"
check "srt to vtt, with a space in the name" "$bin" convert 'two words.srt' --to vtt
check "vtt has a header and the text" sh -c 'grep -q WEBVTT "two words.vtt" && grep -q hello "two words.vtt"'

echo keep > 'two words.vtt'
check "converting again succeeds" "$bin" convert 'two words.srt' --to vtt
check "an existing file is not overwritten" grep -qx keep 'two words.vtt'
check "the new copy gets its own name" test -f 'two words 2.vtt'

check "csv to tsv" "$bin" convert t.csv --to tsv
check "a quoted comma stays in one field" sh -c 'grep -q "$(printf "ada\tx,y")" t.tsv'
check "markdown to html" sh -c '"$0" convert n.md --to html && grep -q "<h1" n.html' "$bin"

check "a missing input fails" exits 1 "$bin" convert nope.srt --to vtt
check "a missing --to fails" exits 1 "$bin" convert t.csv
check "an unknown format fails" exits 1 "$bin" convert t.csv --to nope
check "an unknown command exits 2" exits 2 "$bin" bogus

printf 'junk' > bad.zip
check "a corrupt zip is refused" exits 1 "$bin" convert bad.zip --to extract

mkdir src && echo inside > src/a.txt && (cd src && zip -qr ../good.zip a.txt)
check "a normal zip extracts" "$bin" convert good.zip --to extract
check "the extracted file is intact" sh -c 'grep -rqx inside "$0"/good*/' "$work"

mkdir -p jail/in && echo escaped > jail/payload.txt && (cd jail/in && zip -q ../../evil.zip ../payload.txt)
rm -rf jail
check "a zip that climbs out of its folder is refused" exits 1 "$bin" convert evil.zip --to extract
check "nothing was written outside" test ! -e "$work/payload.txt" -a ! -e "$work/../payload.txt"

exit "$failed"
