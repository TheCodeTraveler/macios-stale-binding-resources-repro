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
	local version="$1" log="$LOGS/build-$version-$2.log"
	dotnet build "$PROJECT" -c Release -f net11.0-ios -p:MauiVersion="$version" -p:Deterministic=true > "$log" 2>&1
	local rc=$?
	say "build with MAUI $version -> exit code $rc (log: $log)"
	return $rc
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
		pass "MAUI $NEW_VERSION build fails with undefined _OBJC_CLASS_\$_MauiKeyValueObserver; obj still holds the $OLD_VERSION binary"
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
