#!/bin/sh
# Runs INSIDE the immich-server container, never on the host:
#   ssh -t khe@docker-vm "docker exec -i immich-server sh -s < ~/homelab/scripts/immich-orient-sidecar.sh"
#   add `-e GO=1` after `-i` to write; `-e UNDO=1` (with GO=1) to remove the tag again.
# Why: Immich decides HEIF by file extension, so a JPEG named .heic (a Google Takeout
# does this) loses its EXIF Orientation and shows stretched. The sidecar's value wins.
# Finds every .heic/.heif under library/ whose bytes are JPEG with an Orientation
# other than 1 and sets XMP-tiff:Orientation in <file>.xmp: added to the sidecar
# Immich already wrote (other tags kept), or a minimal new one. Originals are never
# touched; existing sidecars are tarred first (path printed). Default is a report only.
# After a write: refresh metadata for the assets, see docs/operational-notes.md "Immich".
# Originals live under library/ (storage template on); all 40k assets did on 2026-12-17.
ROOT=/usr/src/app/upload/library
E=$(ls /usr/src/app/server/node_modules/.pnpm/exiftool-vendored.pl@*/node_modules/exiftool-vendored.pl/bin/exiftool 2>/dev/null | head -1)
[ -n "$E" ] || { echo "NO EXIFTOOL"; exit 2; }
W=/tmp/orient-bulk; rm -rf $W; mkdir -p $W
echo "scanning $ROOT (one exiftool pass over every .heic/.heif, ~25 min for 40k files) ..."
"$E" -r -ext heic -ext heif -n -q -if '$FileType eq "JPEG" and defined $Orientation and $Orientation != 1' \
  -p '$Orientation|$Directory/$FileName' "$ROOT" > "$W/list" 2>"$W/err"
scan=$?
if [ -s "$W/err" ]; then echo "exiftool stderr ($(wc -l < "$W/err") lines), first ones:"; head -5 "$W/err"; fi
[ "$scan" -le 1 ] || { echo "SCAN FAILED (exit $scan), nothing changed"; exit 2; }
echo "JPEG-in-heic with orientation != 1: $(wc -l < $W/list)"
echo "by orientation:"; cut -d'|' -f1 $W/list | sort | uniq -c
while IFS='|' read -r o f; do
  x="$f.xmp"
  if [ -e "$x" ]; then echo "$x" >> $W/ex$o; else echo "$f" >> $W/new$o; fi
done < $W/list
echo "sidecar exists: $(cat $W/ex* 2>/dev/null | wc -l)   missing (would be created): $(cat $W/new* 2>/dev/null | wc -l)"
if [ -n "$UNDO" ]; then
  [ -n "$GO" ] || { echo "UNDO dry run, nothing changed"; exit 0; }
  cat $W/ex* 2>/dev/null > $W/allex
  [ -s $W/allex ] && { xargs -d '\n' -a $W/allex "$E" -q -overwrite_original -XMP-tiff:Orientation= && echo "tag removed from $(wc -l < $W/allex) sidecars" || echo "UNDO reported FAILURES"; }
  exit 0
fi
[ -n "$GO" ] || { echo "DRY RUN, nothing changed (GO=1 writes)"; exit 0; }
B=/usr/src/app/upload/orient-sidecar-backup-$(date +%Y%m%d-%H%M).tgz
cat $W/ex* 2>/dev/null > $W/allex
if [ -s "$W/allex" ]; then
  tar czf "$B" -T "$W/allex" || { echo "BACKUP FAILED, nothing changed"; rm -f "$B"; exit 1; }
  echo "backup of existing sidecars: $B"
fi
fail=0
for fl in "$W"/ex*; do
  [ -f "$fl" ] || continue; o=${fl#"$W"/ex}
  if xargs -d '\n' -a "$fl" "$E" -q -overwrite_original -XMP-tiff:Orientation#="$o"; then
    echo "orient=$o set in $(wc -l < "$fl") existing sidecars"
  else
    echo "orient=$o: exiftool reported FAILURES (xargs exit $?), check the sidecars before refreshing"; fail=1
  fi
done
for fl in "$W"/new*; do
  [ -f "$fl" ] || continue; o=${fl#"$W"/new}
  while IFS= read -r f; do
    printf '%s\n' '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>' \
      '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">' \
      '<rdf:Description rdf:about="" xmlns:tiff="http://ns.adobe.com/tiff/1.0/">' \
      "<tiff:Orientation>$o</tiff:Orientation>" '</rdf:Description></rdf:RDF></x:xmpmeta>' '<?xpacket end="w"?>' > "$f.xmp"
  done < "$fl"
  echo "orient=$o: created $(wc -l < $fl) new sidecars"
done
[ "$fail" = 0 ] || echo "SOME WRITES FAILED, see above"
echo "done. Next: refresh metadata for the affected assets (new sidecars also need Jobs > Sidecar > Discover)."
