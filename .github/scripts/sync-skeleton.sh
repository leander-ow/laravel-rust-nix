#!/usr/bin/env bash
# Takes over the changes of a Laravel Rust skeleton release into example/.
#
#   sync-skeleton.sh <tag> <report.md>
#
# Only files that were never changed here are updated: their content equals some
# earlier version of the same file in the skeleton. Files with changes of our own
# stay as they are and are listed in the report if the skeleton changed them.
# The result is staged, not committed. Needs the skeleton's tags in refs/skeleton/.
set -euo pipefail
export LC_ALL=C

tag=$1
report=$2
dir=example
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Lines of "<mode> <blob><TAB><path>", sorted.
tree() { git ls-tree -r "$1" | sed 's/ blob / /' | sort; }
tree "HEAD:$dir" > "$tmp/ours"
tree "refs/skeleton/$tag" > "$tmp/new"

# The release example/ is based on: the one it shares the most files with.
base=
best=-1
while read -r candidate; do
  tree "refs/skeleton/$candidate" > "$tmp/candidate"
  same=$(comm -12 "$tmp/ours" "$tmp/candidate" | wc -l)
  if [ "$same" -ge "$best" ]; then
    best=$same
    base=$candidate
    cp "$tmp/candidate" "$tmp/base"
  fi
  if [ "$candidate" = "$tag" ]; then break; fi
done < <(git for-each-ref --sort=v:refname --format='%(refname:lstrip=2)' refs/skeleton/)

# Every version a file ever had in the skeleton, up to the new release.
git log -m --root --raw --no-abbrev --no-renames --format= "refs/skeleton/$tag" \
  | awk -F '\t' '{ split($1, f, " "); print f[2] " " f[4] "\t" $2 }' | sort -u > "$tmp/history"

declare -A ours new based known
while IFS=$'\t' read -r entry path; do ours[$path]=$entry; done < "$tmp/ours"
while IFS=$'\t' read -r entry path; do new[$path]=$entry; done < "$tmp/new"
while IFS=$'\t' read -r entry path; do based[$path]=$entry; done < "$tmp/base"
while IFS=$'\t' read -r entry path; do known["$entry $path"]=1; done < "$tmp/history"

updated=()
manual=()
while read -r path; do
  have=${ours[$path]-}
  want=${new[$path]-}
  was=${based[$path]-}
  if [ "$have" = "$want" ]; then continue; fi
  if [ -z "$have" ]; then
    # New in the skeleton. A file it already had before was removed here on purpose.
    if [ -n "$was" ]; then
      if [ "$was" != "$want" ]; then manual+=("$path"); fi
      continue
    fi
  elif [ -z "${known["$have $path"]-}" ]; then
    # Changed or added here.
    if [ "$was" != "$want" ]; then manual+=("$path"); fi
    continue
  fi
  if [ -z "$want" ]; then
    git rm -q -- "$dir/$path"
  else
    git update-index --add --cacheinfo "${want% *},${want#* },$dir/$path"
    git checkout-index -q -f -- "$dir/$path"
  fi
  updated+=("$path")
done < <(cut -f2 "$tmp/ours" "$tmp/new" | sort -u)

{
  echo "Takes over the changes of the [skeleton release $tag](https://github.com/laravel/rust/releases/tag/$tag) for files that have no changes of our own ([diff](https://github.com/laravel/rust/compare/$base...$tag))."
  if [ ${#manual[@]} -gt 0 ]; then
    echo
    echo "**Needs a manual merge**, because the files differ from the skeleton here:"
    echo
    # shellcheck disable=SC2016 # Markdown backticks
    printf -- '- [ ] `%s`\n' "${manual[@]}"
  fi
} > "$report"

echo "Base $base, new release $tag: ${#updated[@]} updated, ${#manual[@]} to merge by hand"
if [ ${#updated[@]} -gt 0 ]; then printf '  updated %s\n' "${updated[@]}"; fi
if [ ${#manual[@]} -gt 0 ]; then printf '  manual  %s\n' "${manual[@]}"; fi
