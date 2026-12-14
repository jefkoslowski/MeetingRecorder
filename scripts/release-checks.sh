#!/bin/sh
# The checks scripts/make-dmg.sh runs on a release, one per subcommand so scripts/release-checks-test.sh can run each
# against a good and a bad input. Each exits non-zero with a message on stderr.
#   version <project.yml> <core/Cargo.toml> <core/Cargo.lock>   a stable x.y.z, the same in all three
#   lipo <app>                  every Mach-O in the app lists arm64 and x86_64
#   resources <app> <repo>      the app carries LICENSE, OriginalLicense.txt and ThirdPartyNotices.txt, identical to the repository's
#   runtime <app>               the signature has the hardened runtime flag
#   authority <app> <name>      the signing certificate (the first Authority line) has the common name <name>
set -eu
die() { echo "$*" >&2; exit 1; }
cmd=${1:-}; [ $# -gt 0 ] && shift
case "$cmd" in
  version)
    [ $# -eq 3 ] || die "usage: release-checks.sh version <project.yml> <Cargo.toml> <Cargo.lock>"
    app=$(sed -n 's/^ *CFBundleShortVersionString: "\{0,1\}\([^" ]*\)"\{0,1\} *$/\1/p' "$1" | head -n 1)
    cargo=$(sed -n 's/^version = "\([^"]*\)"$/\1/p' "$2" | head -n 1)
    lock=$(awk '/^name = "meeting-core"$/ { getline; if ($1 == "version") { gsub(/"/, "", $3); print $3 } }' "$3")
    [ -n "$app" ] || die "no CFBundleShortVersionString in $1"
    # The update list has one stable channel: a suffix such as -beta.1 would be offered to every user.
    printf '%s' "$app" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || die "version $app is not a stable x.y.z; a release has no suffix"
    [ "$app" = "$cargo" ] || die "version $app in project.yml differs from $cargo in core/Cargo.toml"
    [ "$app" = "$lock" ] || die "version $app differs from $lock in core/Cargo.lock; run cargo build in core after bumping"
    ;;
  lipo)
    [ $# -eq 1 ] || die "usage: release-checks.sh lipo <app>"
    found=0
    # find -print0 and read -d are not in POSIX sh; paths here are the app's own, and a newline in one is not supported.
    while IFS= read -r f; do
      case "$(file -b "$f")" in *Mach-O*) ;; *) continue ;; esac
      found=1
      archs=$(lipo -archs "$f" 2>/dev/null) || die "lipo cannot read $f"
      for want in arm64 x86_64; do
        case " $archs " in *" $want "*) ;; *) die "$f lacks $want (it has: $archs)" ;; esac
      done
    done <<LIST
$(find "$1" -type f)
LIST
    [ "$found" = 1 ] || die "no Mach-O file in $1"
    ;;
  resources)
    [ $# -eq 2 ] || die "usage: release-checks.sh resources <app> <repo>"
    for pair in "LICENSE:$2/LICENSE" "OriginalLicense.txt:$2/App/Resources/OriginalLicense.txt" "ThirdPartyNotices.txt:$2/App/Resources/ThirdPartyNotices.txt"; do
      name=${pair%%:*}; source=${pair#*:}
      cmp -s "$source" "$1/Contents/Resources/$name" || die "$1/Contents/Resources/$name is missing or differs from the repository's copy"
    done
    ;;
  runtime)
    [ $# -eq 1 ] || die "usage: release-checks.sh runtime <app>"
    codesign -dv "$1" 2>&1 | grep -q "flags=.*runtime" || die "the hardened runtime flag is missing from $1"
    ;;
  authority)
    [ $# -eq 2 ] || die "usage: release-checks.sh authority <app> <identity>"
    # The short listing omits Authority; --verbose=2 prints it.
    # Only the first Authority line is the signing certificate; the rest are its issuers up to the root.
    # An empty name would equal the empty Authority of an unsigned or ad hoc build.
    [ -n "$2" ] || die "no signing authority name was given"
    [ "$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)" = "$2" ] || die "$1 is not signed by $2"
    ;;
  *) die "usage: release-checks.sh version|lipo|resources|runtime|authority ..." ;;
esac
