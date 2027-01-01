#!/bin/sh
# Opens every video, thumbnail and document the database refers to, the way the API will: through
# the read-only mounts, as the API's user. Catches file names whose case differs from the database,
# missing files, and folder permissions that keep the container out. Changes nothing.
#
# Run `cutover.sh media-paths` first; it writes the list this reads. See deploy/README.md.
list="${1:-/backups/media-paths.txt}"
[ -r "$list" ] || { echo "cannot read $list: run 'cutover.sh media-paths' first" >&2; exit 2; }

total=0; bad=0
while IFS='|' read -r root path; do
    [ -n "$path" ] || continue
    total=$((total + 1))
    full="/srv/$root/$path"
    if [ -f "$full" ] && head -c 1 "$full" >/dev/null 2>&1; then continue; fi
    bad=$((bad + 1))
    if [ -f "$full" ]; then
        echo "UNREADABLE  $root/$path"
        continue
    fi
    # Compare whole lines literally rather than with find -ipath, where [ ] * ? are wildcards.
    actual="$(cd "/srv/$root" 2>/dev/null && find . -type f 2>/dev/null | sed 's|^\./||' | grep -ixF -- "$path" | head -n 1)"
    if [ -n "$actual" ]; then
        echo "CASE        $root/$path  (on disk: $actual)"
    else
        echo "MISSING     $root/$path"
    fi
done < "$list"

[ "$total" -gt 0 ] || { echo "$list is empty" >&2; exit 2; }
echo "$total checked, $bad with problems"
[ "$bad" -eq 0 ]
