#!/bin/bash
# What UPDATE NOW does with the downloaded zip, without the game: mp_update.gd's install() puts a release zip over
# an old mod folder. bash dev/update_install_test.sh <godot binary> [release zip]. Needs unzip.
# Pass: the mod folder is the zip's, byte for byte, the old one is in mods_backup, a wrong version changes nothing.
set -e
root=$(cd "$(dirname "$0")/.." && pwd); godot=$1; version=$(grep -oP 'const VERSION := "\K[^"]+' "$root/mods/needle_party/mp.gd")
zip=$(realpath -m "${2:-$root/release/NeedleCrew-$version.zip}")   # godot runs in another folder
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
mkdir -p "$w/mods/needle_party" "$w/t" "$w/zip" "$w/home"; echo 'old' > "$w/mods/needle_party/mp.gd"; echo 'config_version=5' > "$w/project.godot"
cp "$godot" "$w/godot"; cp "$root/mods/needle_party/mp_update.gd" "$w/t/"
cat > "$w/t/run.gd" <<G
extends SceneTree
class Mod extends Node:
	const VERSION := "0.0.1"
	var base_dir := ""
func _initialize() -> void:
	var u: Node = load("res://t/mp_update.gd").new()
	u.mp = Mod.new()
	print("wrong version: '%s'" % u.install("$zip", "9.9.9", ""))
	print("damaged: '%s'" % u.install("$zip", "$version", "sha256:00"))
	print("still old: %s" % (FileAccess.get_file_as_string("$w/mods/needle_party/mp.gd") == "old\n"))
	print("install: '%s'" % u.install("$zip", "$version", ""))
	quit()
G
HOME=$w/home "$w/godot" --headless --path "$w" -s res://t/run.gd 2>&1 | grep -E "^(wrong|damaged|still|install)|SCRIPT ERROR"
unzip -q "$zip" -d "$w/zip"
diff -r "$w/zip/mods/needle_party" "$w/mods/needle_party" && [ "$(cat "$w"/mods_backup/*/mp.gd)" = old ] && echo PASS
