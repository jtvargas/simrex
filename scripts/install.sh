#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
prefix="${PREFIX:-$HOME/.local}"

echo "Building simrex (release). The first build compiles the gRPC stack and takes a few minutes."
swift build -c release --product simrex
binary="$(swift build -c release --show-bin-path)/simrex"

mkdir -p "$prefix/bin"
stage="$(mktemp -d "$prefix/bin/.simrex.XXXXXX")"
trap 'rm -f "$stage/simrex"; rmdir "$stage"' EXIT
install -m 755 "$binary" "$stage/simrex"
strip -x "$stage/simrex"
identity="${SIMREX_SIGN_IDENTITY:--}"
if [ "$identity" = - ]; then
  codesign --force --sign - "$stage/simrex"
else
  codesign --force --options runtime --timestamp --sign "$identity" "$stage/simrex"
fi
codesign --verify --strict "$stage/simrex"
"$stage/simrex" --version >/dev/null
mv -f "$stage/simrex" "$prefix/bin/simrex"

echo "Installed $prefix/bin/simrex ($("$prefix/bin/simrex" --version))"
case ":$PATH:" in
  *":$prefix/bin:"*) ;;
  *) echo "Add $prefix/bin to your PATH to run it as 'simrex'." ;;
esac
echo "Next: simrex doctor"
