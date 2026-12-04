#!/usr/bin/env bash
# usage: run-leg.sh upgrade-bug | upgrade-control | downgrade-bug
# Exit 0 only when the leg observed exactly the outcome it expects; the bug legs expect the bug.
set -uo pipefail

LEG="${1:?leg name}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/StaleNative/StaleNative.csproj"
OLD_VERSION=11.0.0
NEW_VERSION=11.0.10
LOGS="$ROOT/logs/$LEG"
RESULTS="$ROOT/results/$LEG"
SUMMARY="$RESULTS/summary.txt"
mkdir -p "$LOGS" "$RESULTS"
: > "$SUMMARY"

say() { echo "$*" | tee -a "$SUMMARY"; }
fail() { say "LEG-FAILED: $*"; echo "{\"leg\":\"$LEG\",\"passed\":false,\"reason\":\"$*\"}" > "$RESULTS/results.json"; exit 1; }

build_with_maui() {
	local version="$1"
	local log="$LOGS/build-$version-$2.log"
	dotnet build "$PROJECT" -c Release -f net11.0-ios -p:MauiVersion="$version" -p:Deterministic=true > "$log" 2>&1
	local rc=$?
	say "build with MAUI $version -> exit code $rc (log: $log)"
	assert_resolved_maui_version "$version"
	return $rc
}

# Without this, a restore that silently kept the previous version would let a leg pass without any version change.
assert_resolved_maui_version() {
	local version="$1" other assets="$ROOT/StaleNative/obj/project.assets.json"
	[ -f "$assets" ] || fail "no project.assets.json after the build with MAUI $version"
	grep -q "\"Microsoft.Maui.Core/$version\"" "$assets" || fail "restore did not resolve Microsoft.Maui.Core $version"
	for other in "$OLD_VERSION" "$NEW_VERSION"; do
		[ "$other" = "$version" ] && continue
		if grep -q "\"Microsoft.Maui.Core/$other\"" "$assets"; then fail "restore resolved Microsoft.Maui.Core $other as well as $version"; fi
	done
	say "restore resolved Microsoft.Maui.Core $version"
}

record_versions() {
	local dotnet_root pack
	say "dotnet --version: $(dotnet --version 2>&1)"
	say "dotnet workload --version: $(dotnet workload --version 2>&1 | head -n 1)"
	dotnet_root="$(dirname "$(readlink "$(command -v dotnet)" 2>/dev/null || command -v dotnet)")"
	pack="$(ls -d "$dotnet_root"/packs/Microsoft.iOS.Sdk.net11.0_*/* 2>/dev/null | sort | tail -n 1)"
	say "Microsoft.iOS.Sdk pack: ${pack:+$(basename "$(dirname "$pack")")/$(basename "$pack")}"
	dotnet workload list 2>&1 | grep -i 'ios' | while IFS= read -r line; do say "workload list: $line"; done
	say "xcodebuild: $(xcodebuild -version 2>&1 | tr '\n' ' ')"
}

extraction_dir() { find "$ROOT/StaleNative/obj" -type d -name 'Microsoft.Maui.resources.zip' | head -n 1; }
package_zip() { ls "$HOME"/.nuget/packages/microsoft.maui.core/"$1"/lib/net11.0-ios*/Microsoft.Maui.resources.zip | head -n 1; }
file_time() { stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$1"; }

# Prints one line per extracted MauiPlatformInterop binary and returns 0 only when all of them are byte-identical to the package's.
extraction_matches_package() {
	local version="$1" dir zip checked=0 mismatched=0
	dir="$(extraction_dir)"; [ -n "$dir" ] || fail "no extraction folder under obj"
	zip="$(package_zip "$version")"; [ -f "$zip" ] || fail "package $version has no resources zip"
	say "package $version zip modified: $(file_time "$zip")"
	while IFS= read -r stamp; do say "extraction stamp modified:    $(file_time "$stamp") (${stamp#"$ROOT"/})"; done < <(find "$dir" -type f -name '*.stamp')
	while IFS= read -r extracted; do
		local rel="${extracted#"$dir"/}"
		local want got
		want="$(unzip -p "$zip" "$rel" | shasum -a 256 | cut -d' ' -f1)"
		got="$(shasum -a 256 "$extracted" | cut -d' ' -f1)"
		checked=$((checked + 1))
		if [ "$want" = "$got" ]; then say "  MATCH    $rel"; else say "  MISMATCH $rel (package ${want:0:12}, extracted ${got:0:12})"; mismatched=$((mismatched + 1)); fi
	done < <(find "$dir" -type f -name MauiPlatformInterop)
	[ "$checked" -gt 0 ] || fail "no MauiPlatformInterop binary found in the extraction folder"
	[ "$mismatched" -eq 0 ]
}

clean_tree() { rm -rf "$ROOT/StaleNative/obj" "$ROOT/StaleNative/bin"; }

pass() {
	say "LEG-PASSED: $*"
	echo "{\"leg\":\"$LEG\",\"passed\":true,\"observed\":\"$*\"}" > "$RESULTS/results.json"
	exit 0
}

record_versions
clean_tree
case "$LEG" in
upgrade-bug|upgrade-control)
	build_with_maui "$OLD_VERSION" first || fail "baseline build with MAUI $OLD_VERSION failed"
	extraction_matches_package "$OLD_VERSION" || fail "baseline extraction does not match MAUI $OLD_VERSION"

	if [ "$LEG" = upgrade-control ]; then
		rm -rf "$(extraction_dir)"
		say "deleted the extraction folder (its stamps live inside it)"
	fi

	build_with_maui "$NEW_VERSION" second; rc=$?
	if [ "$LEG" = upgrade-bug ]; then
		[ "$rc" -ne 0 ] || fail "build with MAUI $NEW_VERSION succeeded, expected the link error"
		grep -q '_OBJC_CLASS_\$_MauiKeyValueObserver' "$LOGS/build-$NEW_VERSION-second.log" || fail "build failed, but not with the MauiKeyValueObserver undefined symbol"
		if extraction_matches_package "$NEW_VERSION"; then fail "extraction already matches MAUI $NEW_VERSION"; fi
		extraction_matches_package "$OLD_VERSION" || fail "stale extraction is not the $OLD_VERSION binary either"
		pass "MAUI $NEW_VERSION build fails with an undefined MauiKeyValueObserver symbol; obj still holds the $OLD_VERSION binary"
	else
		[ "$rc" -eq 0 ] || fail "build with MAUI $NEW_VERSION failed after deleting the extraction folder"
		extraction_matches_package "$NEW_VERSION" || fail "extraction does not match MAUI $NEW_VERSION after re-extraction"
		pass "MAUI $NEW_VERSION build succeeds and obj holds the $NEW_VERSION binary"
	fi
	;;
downgrade-bug)
	build_with_maui "$NEW_VERSION" first || fail "baseline build with MAUI $NEW_VERSION failed"
	extraction_matches_package "$NEW_VERSION" || fail "baseline extraction does not match MAUI $NEW_VERSION"
	build_with_maui "$OLD_VERSION" second || fail "build with MAUI $OLD_VERSION failed; the downgrade is expected to build"
	if extraction_matches_package "$OLD_VERSION"; then fail "extraction already matches MAUI $OLD_VERSION"; fi
	extraction_matches_package "$NEW_VERSION" || fail "stale extraction is not the $NEW_VERSION binary either"
	pass "MAUI $OLD_VERSION build succeeds but silently links the $NEW_VERSION native binary"
	;;
*) fail "unknown leg $LEG" ;;
esac
