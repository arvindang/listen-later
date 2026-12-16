#!/bin/sh
# Run once after cloning. Fetches what isn't in git, then creates the Xcode project.
set -e
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen"; exit 1; }

if [ ! -f App/Models/bundle.json ]; then
  echo "Downloading the voice (96 MB)"
  tmp=$(mktemp -d)
  curl -fL --progress-bar -o "$tmp/model.zip" https://github.com/gradium-ai/xn-ptts/releases/download/v0.9.0/phonon-31m-en-coreml.zip
  unzip -q "$tmp/model.zip" -d "$tmp"
  rm -rf App/Models
  mv "$(dirname "$(find "$tmp" -name bundle.json | head -1)")" App/Models
  rm -rf "$tmp"
fi

# Test articles, from The Conversation. Kept out of git because they aren't ours to republish.
# Automated builds go without them.
mkdir -p App/Articles
article() {
  [ -n "$CI" ] || [ -f "App/Articles/$1.json" ] && return
  curl -fsSL -A "Mozilla/5.0" -o "App/Articles/$1.html" "https://theconversation.com/$2"
  python3 tools/extract-article.py "App/Articles/$1.html" "App/Articles/$1.json"
  rm "App/Articles/$1.html"
}
article memories why-your-holiday-memories-keep-changing-and-how-misremembering-together-can-be-a-gift-296119
article bills heres-why-your-electric-bills-have-gone-up-so-much-like-mine-have-298220
article evolution dentistry-violence-proteins-and-species-interbreeding-here-are-2026s-biggest-discoveries-in-human-evolution-295613

xcodegen generate
echo "Ready: open Readio.xcodeproj"
