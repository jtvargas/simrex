#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
prefix="${PREFIX:-$HOME/.local}"

echo "Building simrex (release). The first build compiles the gRPC stack and takes a few minutes."
swift build -c release --product simrex
binary="$(swift build -c release --show-bin-path)/simrex"

mkdir -p "$prefix/bin"
install -m 755 "$binary" "$prefix/bin/simrex"
strip -x "$prefix/bin/simrex" 2>/dev/null || true
codesign --force --sign - "$prefix/bin/simrex" 2>/dev/null || true

echo "Installed $prefix/bin/simrex ($("$prefix/bin/simrex" --version))"
case ":$PATH:" in
  *":$prefix/bin:"*) ;;
  *) echo "Add $prefix/bin to your PATH to run it as 'simrex'." ;;
esac
echo "Next: simrex doctor"
