#!/bin/sh
# Installs the part of retroarch-assets the menus use: Ozone's, Material
# UI's (glui) and XMB's monochrome theme's pictures and fonts, RGUI's
# themes and the fallback fonts (pkg), with their licences. The menu
# sounds are left out: they are CC BY-NC (not for commercial use).
# Usage: install-assets.sh ASSETS-TREE TARGET DOC-FOLDER
set -e
source_tree=$1
target=$2
documents=$3

mkdir -p "$target/xmb" "$documents/assets"
for folder in ozone glui rgui pkg; do
	cp -R "$source_tree/$folder" "$target/$folder"
done
cp -R "$source_tree/xmb/monochrome" "$target/xmb/monochrome"
# The pictures' sources and the notes are not needed at run time
find "$target" \( -name '*.xcf' -o -name '*.md' -o -name '*.txt' \) -exec rm -f {} +
find "$target" -type d -exec chmod 0755 {} +
find "$target" -type f -exec chmod 0644 {} +
install -m 0644 "$source_tree/COPYING" "$documents/COPYING.assets"
# The fonts' licences and notes
for file in pkg/chinese-fallback-font.txt pkg/fallback-font.txt pkg/korean-fallback-font.txt \
	fonts/DejaVuSans.LICENSE.txt fonts/mplus-1pLICENSE_E.txt glui/README.md ozone/README.md; do
	install -m 0644 "$source_tree/$file" "$documents/assets/$(echo "$file" | tr / -)"
done
