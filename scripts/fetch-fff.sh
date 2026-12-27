#!/bin/zsh
# Downloads the pinned fff C library into vendor/fff and verifies its checksum.
set -euo pipefail

root="${0:A:h:h}"
tag="v0.12.1"
case "$(uname -m)" in
  arm64)  arch="aarch64"; sha="913b3a77d8586a6357584afebc2b5e1cfa53db5fc8f65ccc7332b0fda59ecd56" ;;
  x86_64) arch="x86_64";  sha="27a740268eab0ce2dbfbb2f48f9d15c30ce119fa27225d0748bcb8d9199ed1d2" ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

dir="$root/vendor/fff"
lib="$dir/libfff_c.dylib"
mkdir -p "$dir"
if [[ -f "$lib" && "$(shasum -a 256 "$lib" | cut -d' ' -f1)" == "$sha" ]]; then
  exit 0
fi

curl -fsSL -o "$lib" "https://github.com/dmtrKovalenko/fff.nvim/releases/download/$tag/c-lib-$arch-apple-darwin.dylib"
actual="$(shasum -a 256 "$lib" | cut -d' ' -f1)"
if [[ "$actual" != "$sha" ]]; then
  rm -f "$lib"
  echo "Checksum mismatch for fff library: $actual" >&2
  exit 1
fi
echo "Fetched fff $tag ($arch)"
