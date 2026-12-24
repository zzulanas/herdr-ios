#!/bin/sh
# Release builds only: takes the builder's own folder out of the app, so it
# doesn't carry the name of their Mac account.
#
# C code in packages (BoringSSL) compiles __FILE__ in, and package targets don't
# take compiler flags from project.yml. So this blanks the part of those paths up
# to the package's name, in the linked app, with slashes: nothing moves. The paths
# Xcode needs to make the dSYM are other ones, and stay until the strip step
# (DEPLOYMENT_POSTPROCESSING), which runs after the dSYM is made. Signing is last.
#
#   scripts/hide-build-paths.sh <binary>       blank them; fails if any is left
#   scripts/hide-build-paths.sh --check <app>  list files that still name a folder or
#                                              your account: exit 0 none, 1 some, 2 couldn't read
#   scripts/hide-build-paths-test.sh           tests both, on made-up files
set -eu
export LC_ALL=C

if [ "$1" = --check ]; then
  [ -d "$2" ] || { echo "error: no app at $2"; exit 2; }
  # The slash after $2 makes grep follow a link, which is what an archive leaves.
  paths=0; grep -raFl -e /Users/ -e "$HOME/" -e /Volumes/ -e /home/ -e /private/var/ -- "$2/" || paths=$?
  name=0; grep -raFiwl -e "$(id -un)" -- "$2/" || name=$?
  case $paths$name in
    11) echo "no build paths in $2" ;;
    *[!01]*) echo "error: couldn't read all of $2"; exit 2 ;;
    *) exit 1 ;;
  esac
  exit 0
fi

exec /usr/bin/perl - "$1" <<'E2'
use strict;
my $file = shift;
sub fail { print "error: hide-build-paths: $_[0]\n"; exit 1 }
sub content { open(my $f, '<:raw', $file) or fail("can't read $file: $!"); local $/; my $d = <$f>; defined $d or fail("can't read $file: $!"); $d }
sub blank { $_[0] =~ s{/Users/[^\0]*?/checkouts/(?:[^\0]*/checkouts/)?(?=[^\0]*\.(?:c|cc|cpp|h|hpp|inc|m|mm)\0)}{"/" x length $&}ge || 0 }

my $data = content();
my $count = blank($data);
# This runs in every build. With nothing to blank, leave the file alone: it may be signed.
if (!$count) { print "no build paths to hide\n"; exit 0 }

# A fresh link has no signature yet, or the linker's own. Any other means an old app
# that Xcode didn't link again, and may not sign again: changing it would break it.
my $signature = qx(/usr/bin/codesign -dv \Q$file\E 2>&1);
$signature =~ /^CodeDirectory/m && $signature !~ /linker-signed/ and fail("$file is already signed; clean the build folder and build again");

my ($new, $mode) = ("$file.hide-build-paths", (stat $file)[2] & 07777);
open(my $out, '>:raw', $new) or fail("can't write next to $file: $!");
unless ((print $out $data) && close($out) && chmod($mode, $new) && rename($new, $file)) { my $e = $!; unlink $new; fail("can't write $file: $e") }
my $left = blank(my $again = content());
$left and fail("$left paths left in $file");
print "hid $count build paths\n";
E2
