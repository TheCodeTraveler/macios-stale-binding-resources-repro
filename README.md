# macios-stale-binding-resources-repro

Repro for a bug in the iOS SDK (dotnet/macios): after a NuGet package version change, an incremental build links the binding resource package extracted for the previous version. Upgrading MAUI 11.0.0 to 11.0.10 without a clean build fails to link; downgrading silently ships the newer native code.

Upstream issue: [dotnet/macios#27634](https://github.com/dotnet/macios/issues/27634)

CI: [run 47293392543](https://github.com/TheCodeTraveler/macios-stale-binding-resources-repro/actions/runs/47293392543) (commit 96490ee)

## Repro

Needs macOS with Xcode 27.2, the .NET SDK from `global.json` and the `maui-ios` workload.

```sh
scripts/run-leg.sh upgrade-bug
```

Exit code 0 means the leg saw the outcome it expects (the bug legs expect the bug). Each run writes `results/<leg>/summary.txt` and build logs under `logs/<leg>/`.

## Observed vs expected

Same app (`StaleNative/`, a one-page MAUI app), same `obj` folder, only `-p:MauiVersion` changes between the two builds.

| | Observed | Expected |
|---|---|---|
| 11.0.0, then 11.0.10 | link error `Undefined symbols ... "_OBJC_CLASS_$_MauiKeyValueObserver"`; `obj/.../Microsoft.Maui.resources.zip/` still holds the 11.0.0 `MauiPlatformInterop` binary | the 11.0.10 binary is extracted and the build links |
| 11.0.10, then 11.0.0 | build succeeds, with the 11.0.10 native binary | the 11.0.0 binary is extracted |

## Versions

- .NET SDK 11.0.100, `maui-ios` workload (newest workload set at run time; each leg records the exact `dotnet`, workload, Microsoft.iOS.Sdk and Xcode versions in `results/<leg>/summary.txt`; exact values get pinned here with the CI link)
- Microsoft.Maui.Controls and Core 11.0.0 and 11.0.10
- Xcode 27.2, target `net11.0-ios`, `iossimulator-arm64`, Release (build only, no simulator boot)

## Legs

Each leg is a CI job (`.github/workflows/repro.yml`). The workflow is green only when both bug legs show the bug and the control leg is clean; the job summary lists expected vs observed per leg.

| Leg | What it does | Passes when |
|---|---|---|
| `upgrade-bug` | clean, build 11.0.0, build 11.0.10 | the second build fails with the undefined `MauiKeyValueObserver` symbol, and the extracted binary's sha256 differs from the 11.0.10 package's |
| `upgrade-control` | identical, but deletes `obj/.../Microsoft.Maui.resources.zip/` between the builds | the second build succeeds and the sha256 matches the 11.0.10 package |
| `downgrade-bug` | clean, build 11.0.10, build 11.0.0 | the build succeeds but the extracted binary matches 11.0.10, not 11.0.0 |

Every leg also checks that its first build succeeded and extracted the right binary, so none passes without the app building. The control leg is also the user-side workaround; no fix leg exists because the fix is in the SDK's up-to-date check, which user code cannot change.

## Root cause

- `ResolveNativeReferences` extracts each binding resource package into `$(IntermediateOutputPath)/<zip file name>/` ([ResolveNativeReferences.cs](https://github.com/dotnet/macios/blob/0badf7e52438255b3ff44d8910e502153214d0c1/msbuild/Xamarin.MacDev.Tasks/Tasks/ResolveNativeReferences.cs#L83-L86)), keyed by file name only, not by package path or version.
- `CompressionHelper.TryDecompress` skips extraction when the zip's modified time is not newer than the extraction's `.stamp` ([Decompress.cs](https://github.com/dotnet/macios/blob/0badf7e52438255b3ff44d8910e502153214d0c1/msbuild/Xamarin.MacDev.Tasks/Decompress.cs#L107-L112), [FileCopier.IsUptodate](https://github.com/dotnet/macios/blob/0badf7e52438255b3ff44d8910e502153214d0c1/tools/common/FileCopier.cs#L242-L264)).
- NuGet restores package files with their build-time modified times, so a package version built earlier than the stamp is never extracted. Here 11.0.10's zip dates from 2026-11-09 20:18 UTC (11.0.0's from 2026-11-06 23:49 UTC), and every stamp is written later.
- `unzip -u -o` (Decompress.cs) would also skip older entries after a re-extraction.

Related: [dotnet/macios#27044](https://github.com/dotnet/macios/issues/27044) and [dotnet/macios#27105](https://github.com/dotnet/macios/pull/27105) fix the same kind of problem for managed and AOT files; that PR does not touch this path.

## Recommended fix

- Record the zip's full path, length and modified time (or a hash) in the stamp; extract unless all match.
- On a mismatch, delete the extracted resource first, which makes `unzip -u` safe without other changes.
- Check `_DecompressPlugIns` and `_DecompressXpcServices`, which use the same pattern.
