#!/bin/sh
# Tests hide-build-paths.sh on made-up files in a temporary folder.
cd "$(dirname "$0")" || exit 2
T=$(mktemp -d) || exit 2
trap 'chmod -R u+rwx "$T"; rm -rf "$T"' EXIT
bad=0
# expect <name> <exit code> <text in the output> <arguments...>
expect() {
  what=$1 code=$2 text=$3; shift 3
  out=$(./hide-build-paths.sh "$@" 2>&1); got=$?
  if [ $got = "$code" ] && printf %s "$out" | grep -qF -- "$text"; then echo "ok   $what"
  else echo "FAIL $what: exit $got, wanted $code and '$text': $out"; bad=1; fi
}
same() { if cmp -s "$2" "$3"; then echo "ok   $1"; else echo "FAIL $1"; bad=1; fi; }
P=/Users/example/dd/SourcePackages/checkouts/

expect "missing file" 1 "can't read" "$T/none"
printf 'a\0/Users/example/dd/pkg.build/a.o\0%spkg/dir/\0' $P > "$T/none.bin"; cp "$T/none.bin" "$T/copy"
before=$(stat -f %i,%Fm "$T/copy")
expect "no match" 0 "no build paths to hide" "$T/copy"
same "no match: same bytes" "$T/none.bin" "$T/copy"
[ "$before" = "$(stat -f %i,%Fm "$T/copy")" ] && echo "ok   no match: not written" || { echo "FAIL no match: written"; bad=1; }

printf 'a\0%spkg/a.cc\0b' $P > "$T/one"; chmod 755 "$T/one"
printf 'a\0%spkg/a.cc\0b' "$(printf %s $P | sed 's/./\//g')" > "$T/want"
expect "one match" 0 "hid 1 build paths" "$T/one"
same "one match: only the folder is blanked" "$T/want" "$T/one"
[ -x "$T/one" ] && echo "ok   one match: still executable" || { echo "FAIL not executable"; bad=1; }
expect "one match, again" 0 "no build paths to hide" "$T/one"

printf '%spkg/a.cc\0' $P > "$T/signed app"; codesign -s - "$T/signed app" 2>/dev/null; cp "$T/signed app" "$T/copy"
expect "already signed" 1 "already signed" "$T/signed app"
same "already signed: same bytes" "$T/copy" "$T/signed app"

mkdir "$T/ro"; printf '%spkg/a.cc\0' $P > "$T/ro/b"; chmod 555 "$T/ro"
expect "folder can't be written" 1 "can't write" "$T/ro/b"
printf '%spkg/a.cc\0' $P > "$T/secret"; chmod 000 "$T/secret"
expect "unreadable file" 1 "can't read" "$T/secret"

mkdir "$T/clean" "$T/leak"; echo hello > "$T/clean/x"; printf 'a\0%spkg/a.cc\0' $P > "$T/leak/x"
expect "check: clean" 0 "no build paths" --check "$T/clean"
expect "check: one match" 1 "leak/x" --check "$T/leak"
ln -s "$T/leak" "$T/link"
expect "check: link to the app" 1 "link/x" --check "$T/link"
expect "check: missing app" 2 "no app" --check "$T/none"
for p in /Volumes/disk/a /home/dev/a /private/var/folders/a "by $(id -un)."; do
  echo "$p" > "$T/leak/x"; expect "check: $(echo "$p" | cut -c1-9 | sed 's/^by .*/account name/')" 1 "leak/x" --check "$T/leak"
done
chmod 000 "$T/clean/x"
expect "check: unreadable file" 2 "couldn't read" --check "$T/clean"
[ $bad = 0 ] && echo "all passed" || exit 1
