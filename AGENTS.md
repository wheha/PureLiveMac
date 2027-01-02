# AGENTS.md — PureLiveMac Collaboration Protocol

This repository uses a two-agent workflow: **Antigravity** (Linux cloud VM) handles design, research, implementation, and PR creation; **Grok Build** (Apple macOS VM) handles Xcode compilation, tests, real-machine verification, `.dmg` packaging, and PR merging.

GitHub Actions (`.github/workflows/build-macos.yml`) is **manual-only** (`workflow_dispatch`). Do **not** wait for or rely on automatic CI runs.

---

## 1. Collaboration Workflow & Ownership

### Antigravity (Linux VM — Design & Implementation)
1. Always sync latest `main` before starting new work (`git fetch origin main && git checkout main && git pull origin main`), then branch off `main`.
2. Before implementing a non-trivial feature, check whether a **mature open-source macOS project** (e.g., IINA, Safari/HIG patterns, Kingfisher/Nuke patterns) already solves it cleanly and prefer porting proven approaches.
3. Implement changes, keep `PureLiveMac.xcodeproj/project.pbxproj` updated for any added/removed Swift files, and write deterministic unit tests.
4. Run static invariant checks before pushing (see Section 2).
5. Push the branch and open a PR against `main` containing the standardized **Grok Verification Checklist** (Section 3).
6. Stop after opening the PR — do **not** wait for GitHub Actions. If Grok posts `FAIL` feedback on the PR, read it directly with `gh pr view <PR> --comments` and push follow-up fixes to the same branch.

### Grok Build (Apple macOS VM — Build, Real-Machine Test & Packaging)
1. Fetch and check out the PR branch.
2. Run the deterministic unit tests and Release build from Section 4 (`0 Swift warnings` expected).
3. Launch the built app on the Apple VM and execute every real-machine step listed in the PR's **Grok Verification Checklist**.
4. **Minor fixes directly on the PR branch are authorized**:
   - Trivial compile errors, missing imports, Swift type-checker timeouts, or test-environment quirks may be fixed and pushed directly to the PR branch by Grok Build.
   - Leave a short PR comment summarizing what was changed, then re-run verification.
5. **Logic, UX, or architectural issues**:
   - Post a structured `FAIL` comment on the PR with exact `xcodebuild` errors, failing test names, repro steps, or screenshots so Antigravity can pick them up via `gh pr view --comments`.
6. When everything passes:
   - Package `PureLiveMac-macOS.dmg` and hand it to the user.
   - Post a `PASS` summary comment on the PR (unit test counts, smoke test status, warning count, manual checklist results).
7. **Merge**: After the user approves, Grok Build merges the PR into `main` and deletes the feature branch (`gh pr merge <PR> --merge --delete-branch`).

---

## 2. Project Invariants (Must Not Regress)

- **Playback & Responsiveness First**: Highest available quality, zero-stutter native VideoToolbox playback, and smooth UI responsiveness take priority over transient peak energy spikes (keep steady-state watching power low).
- **Classic macOS 14–15 Sequoia / iOS 18 Visual Style**: Keep `UIDesignRequiresCompatibility = true` in `PureLiveMac/Info.plist`. Do **not** adopt macOS 26 Liquid Glass.
- **No Keychain Prompts**: Platform session cookies are stored in `~/Library/Application Support/PureLiveMac/accounts.json` (`0o700` directory / `0o600` atomic file via `FileAccountStorage`). Keep **0** references to `SecItem`, `Keychain`, or `import Security` under `PureLiveMac/`.
- **Low-Power Hover & Tracking Discipline**: Keep **0** SwiftUI `.onHover` modifiers under `PureLiveMac/` (use boundary-only AppKit tracking via `BoundaryHoverView`). Preserve separated `PlayerNSView` tracking areas (`enterExitTrackingArea` / `moveWakeTrackingArea`) and recycled AppKit `NativeRoomGrid` (`NSCollectionView`).
- **Explicit Xcode Project Lists**: `PureLiveMac.xcodeproj/project.pbxproj` does not use synchronized folders. Whenever adding or deleting Swift files, update `PBXBuildFile`, `PBXFileReference`, `PBXGroup`, and `PBXSourcesBuildPhase` cleanly.

Quick static checks (Linux or macOS):
```bash
rg -n "SecItem|Keychain|import Security" PureLiveMac/ && echo "FAIL: Keychain ref" || echo "OK: 0 Keychain refs"
rg -n "\.onHover\b" PureLiveMac/ && echo "FAIL: .onHover ref" || echo "OK: 0 .onHover refs"
```

---

## 3. Standardized PR Checklist Template (For Antigravity PR Descriptions)

Every PR opened by Antigravity should include:
1. **变更摘要 & 涉及文件** (concise list of changes and key symbols).
2. **静态检查项** (Keychain refs = 0, `.onHover` refs = 0, `UIDesignRequiresCompatibility = 1`, `CFBundleVersion`).
3. **编译与单元测试命令** (pointing to Section 4 and naming newly added tests, `0 Swift warnings` bar).
4. **实机验收步骤** (step-by-step clicks, shortcuts, playback/power checks, and expected behavior).
5. **打包要求** (build Release `.dmg` for user inspection).

---

## 4. Reference macOS Build, Test & Packaging Commands (For Grok Build)

### Deterministic Unit Tests (8 suites)
```bash
set -o pipefail
xcodebuild \
  -project PureLiveMac.xcodeproj \
  -scheme PureLiveMac \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=YES \
  ENABLE_APP_SANDBOX=NO \
  -only-testing:PureLiveMacTests/AudioTimingTests \
  -only-testing:PureLiveMacTests/QualitySelectionTests \
  -only-testing:PureLiveMacTests/LoginQualityTests \
  -only-testing:PureLiveMacTests/FLVDemuxerTests \
  -only-testing:PureLiveMacTests/LiveSyncControllerTests \
  -only-testing:PureLiveMacTests/CategoryChipBarTests \
  -only-testing:PureLiveMacTests/ShortcutTests \
  -only-testing:PureLiveMacTests/AudienceMetricTests \
  test
```

### Live Network Smoke Tests (Advisory)
```bash
set -o pipefail
xcodebuild \
  -project PureLiveMac.xcodeproj \
  -scheme PureLiveMac \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=YES \
  ENABLE_APP_SANDBOX=NO \
  -only-testing:PureLiveMacTests/SiteResolveTests \
  -only-testing:PureLiveMacTests/PlaybackSmokeTests \
  test
```

### Release Build & `.dmg` Packaging
```bash
set -o pipefail
xcodebuild \
  -project PureLiveMac.xcodeproj \
  -scheme PureLiveMac \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedDataRelease \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=YES \
  ENABLE_APP_SANDBOX=NO \
  build

APP=$(find DerivedDataRelease/Build/Products/Release -maxdepth 2 -name 'PureLiveMac.app' | head -n 1)
test -d "$APP"
rm -rf dist dmg_root && mkdir -p dist dmg_root
ditto -c -k --keepParent "$APP" dist/PureLiveMac-macOS.app.zip
cp -R "$APP" dmg_root/PureLiveMac.app
ln -s /Applications dmg_root/Applications
hdiutil create -volname "PureLiveMac" -srcfolder dmg_root -ov -format UDZO dist/PureLiveMac-macOS.dmg
plutil -p "$APP/Contents/Info.plist" | grep -E "UIDesignRequiresCompatibility|CFBundleShortVersionString|CFBundleVersion"
```
