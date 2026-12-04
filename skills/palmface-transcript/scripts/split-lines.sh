#!/bin/bash
# split-lines.sh: turn a raw transcript into one sentence per numbered line, or cut such a
# lines file into chunks of about N words.
#   split-lines.sh RAW [OUT]              write "L<n> [r<k> <time>] Speaker: sentence" lines
#   split-lines.sh --chunks WORDS LINES   print one L<a>-L<b> per chunk
# Reads bytes only (LC_ALL=C, stock awk), so umlauts pass through untouched. Writes nothing
# but OUT (and only on success): no temp files.
# Exit codes: 0 ok, 1 no sentences (or no lines to chunk), 2 usage error or unusable file.
set -u

usage() {
  echo "usage:"
  echo "  split-lines.sh RAW [OUT]"
  echo "  split-lines.sh --chunks WORDS LINES"
  echo "  split-lines.sh -h | --help"
  echo "RAW is a transcript; stdout (or OUT) gets one sentence per line:"
  echo "  L3 [r4 00:01:10] Ana: Hello there."
  echo "WORDS is a positive whole number, LINES a lines file made by the first form."
  echo "exit: 0 ok, 1 nothing to output, 2 usage error"
}

die() { # exit code, message
  echo "split-lines: $2" >&2
  exit "$1"
}

# Shared awk helper: label_end(s) returns the length of a leading "Speaker: " label
# (1 to 3 words, each starting with an ASCII capital, then colon and space), or 0.
AWK_LABEL='
function label_end(s,   n, pos, nw, e, ch, c) {
  n = length(s); pos = 1; nw = 0
  while (nw < 3) {
    c = substr(s, pos, 1)
    if (c == "" || index("ABCDEFGHIJKLMNOPQRSTUVWXYZ", c) == 0) return 0
    e = pos
    while (e <= n) { ch = substr(s, e, 1); if (ch == " " || ch == ":") break; e++ }
    nw++
    ch = substr(s, e, 1)
    if (ch == ":") { if (substr(s, e + 1, 1) == " ") return e + 1; return 0 }
    if (ch != " ") return 0
    pos = e + 1
  }
  return 0
}
'

# Splitter. A sentence ends at . ! or ? (a run), plus closing quotes or brackets, then a
# space; not when the next word starts lowercase (ASCII, or the UTF-8 pairs for a-umlaut,
# o-umlaut, u-umlaut, sharp s), nor after a single "." that follows a listed abbreviation or
# a single capital letter.
# shellcheck disable=SC2016  # awk program, no shell expansion wanted
AWK_SPLIT='
function lowerat(t, k,   c, c2) {
  c = substr(t, k, 1)
  if (c == "") return 0
  if (index("abcdefghijklmnopqrstuvwxyz", c) > 0) return 1
  if (c == "\303") {
    c2 = substr(t, k + 1, 1)
    if (c2 == "\244" || c2 == "\266" || c2 == "\274" || c2 == "\237") return 1
  }
  return 0
}
function isabbr(t, p,   ws, w) {
  ws = p - 1
  while (ws >= 1 && substr(t, ws, 1) != " ") ws--
  w = substr(t, ws + 1, p - ws - 1)
  while (length(w) > 0 && index("([\"\047", substr(w, 1, 1)) > 0) w = substr(w, 2)
  if (w == "") return 0
  if (length(w) == 1 && index("ABCDEFGHIJKLMNOPQRSTUVWXYZ", w) > 0) return 1
  return index(" Dr Mr Mrs Ms Prof St vs Jr Sr e.g i.e approx ", " " w " ") > 0
}
function emit(sent) {
  sub(/^[ \t]+/, "", sent); sub(/[ \t]+$/, "", sent)
  if (sent == "") return
  cnt++
  printf "L%d %s %s%s\n", cnt, tag, (spk != "" ? spk ": " : ""), sent
}
{
  line = $0
  sub(/\r$/, "", line)
  if (NR == 1 && substr(line, 1, 3) == "\357\273\277") line = substr(line, 4)
  if (line ~ /^[ \t]*$/) next
  sub(/^[ \t]+/, "", line)
  ts = ""
  tl = 0
  if (match(line, /^\[[0-9][0-9]?:[0-9][0-9](:[0-9][0-9])?\]/)) { tl = RLENGTH; ts = substr(line, 2, tl - 2) }
  else if (match(line, /^\([0-9][0-9]?:[0-9][0-9](:[0-9][0-9])?\)/)) { tl = RLENGTH; ts = substr(line, 2, tl - 2) }
  else if (match(line, /^[0-9][0-9]?:[0-9][0-9]:[0-9][0-9]/)) { tl = RLENGTH; ts = substr(line, 1, tl) }
  if (tl > 0) {
    if (substr(line, tl + 1, 1) == " " || substr(line, tl + 1, 1) == "\t") {
      line = substr(line, tl + 1)
      sub(/^[ \t]+/, "", line)
    } else if (tl == length(line)) line = ""   # a timestamp alone on its line: no sentence
    else ts = ""
  }
  s = line
  ll = label_end(s)
  if (ll > 0) { spk = substr(s, 1, ll - 2); s = substr(s, ll + 1) }
  tag = "[r" NR (ts != "" ? " " ts : "") "]"
  n = length(s); st = 1; i = 1
  while (i <= n) {
    c = substr(s, i, 1)
    if (c != "." && c != "!" && c != "?") { i++; continue }
    j = i
    while (j < n && index(".!?", substr(s, j + 1, 1)) > 0) j++
    k = j + 1
    while (k <= n) {
      c1 = substr(s, k, 1)
      if (index("\"\047)]", c1) > 0) k++
      else if (c1 == "\342" && (substr(s, k, 3) == "\342\200\235" || substr(s, k, 3) == "\342\200\231")) k += 3
      else if (c1 == "\302" && substr(s, k, 2) == "\302\273") k += 2
      else break
    }
    if (k > n) break
    if (substr(s, k, 1) == " ") {
      m = k
      while (m <= n && substr(s, m, 1) == " ") m++
      if (m > n) break
      brk = 1
      if (lowerat(s, m)) brk = 0
      else if (j == i && c == "." && isabbr(s, i)) brk = 0
      if (brk) { emit(substr(s, st, k - st)); st = m }
    }
    i = k
  }
  emit(substr(s, st))
}
'

# Chunker: counts the words of the sentence text only (no L<n> [...] tag, no label).
# shellcheck disable=SC2016
AWK_CHUNK='
/^L[0-9]+ / {
  match($0, /^L[0-9]+/)
  num = substr($0, 2, RLENGTH - 1) + 0
  t = $0
  sub(/^L[0-9]+ /, "", t)
  if (t ~ /^\[[^]]*\] /) sub(/^\[[^]]*\] /, "", t)
  ll = label_end(t)
  if (ll > 0) t = substr(t, ll + 1)
  $0 = t
  if (!open) { cs = num; w = 0; open = 1 }
  w += NF
  last = num
  if (w >= words) { nch++; ca[nch] = cs; cb[nch] = num; open = 0; w = 0 }
}
END {
  if (open) {
    if (nch > 0 && 2 * w < words) cb[nch] = last
    else { nch++; ca[nch] = cs; cb[nch] = last }
  }
  for (q = 1; q <= nch; q++) printf "L%d-L%d\n", ca[q], cb[q]
}
'

[ $# -eq 0 ] && { usage >&2; die 2 "missing arguments"; }
for a in "$@"; do
  case "$a" in -h | --help) usage; exit 0 ;; esac
done

case "$1" in
  --chunks)
    [ $# -eq 3 ] || die 2 "--chunks needs WORDS and LINES"
    W=$2
    LINES_FILE=$3
    case "$W" in
      '' | *[!0-9]*) die 2 "WORDS must be a positive whole number, got: $W" ;;
      *[!0]*) ;;
      *) die 2 "WORDS must be a positive whole number, got: $W" ;;
    esac
    { [ -f "$LINES_FILE" ] && [ -r "$LINES_FILE" ]; } || die 2 "cannot read $LINES_FILE"
    out=$(LC_ALL=C awk -v words="$W" "$AWK_LABEL$AWK_CHUNK" < "$LINES_FILE")
    [ -n "$out" ] || die 1 "no lines in $LINES_FILE"
    printf '%s\n' "$out"
    exit 0
    ;;
  -*) die 2 "unknown option: $1" ;;
esac

[ $# -le 2 ] || die 2 "too many arguments"
RAW=$1
OUT=${2-}
{ [ -f "$RAW" ] && [ -r "$RAW" ]; } || die 2 "cannot read $RAW"
if [ $# -eq 2 ]; then
  case "$OUT" in
    -*) die 2 "unknown option: $OUT" ;;
    */*)
      OUTDIR=${OUT%/*}
      [ -n "$OUTDIR" ] || OUTDIR=/
      ;;
    *) OUTDIR=. ;;
  esac
  [ -d "$OUTDIR" ] || die 2 "the folder of $OUT does not exist"
  [ -d "$OUT" ] && die 2 "$OUT is a folder"
  [ "$RAW" -ef "$OUT" ] && die 2 "OUT is the same file as RAW"
fi

out=$(LC_ALL=C awk "$AWK_LABEL$AWK_SPLIT" < "$RAW")
[ -n "$out" ] || die 1 "no sentences in $RAW"
if [ $# -eq 2 ]; then
  printf '%s\n' "$out" > "$OUT" || die 2 "cannot write $OUT"
else
  printf '%s\n' "$out"
fi
exit 0
