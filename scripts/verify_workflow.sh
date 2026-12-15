#!/usr/bin/env bash
# ==============================================================================
# Automated CI & Workflow Sanity Verification Script
#
# Prevents regression or breaking changes to the unsigned IPA builder,
# workflow files, project settings, or repository structure.
# ==============================================================================

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "=== Verifying CI / Workflow / Build Pipeline Integrity ==="

ERRORS=0

# 1. Verify build script
if [ ! -f "scripts/build_ipa.sh" ]; then
  echo "❌ Missing scripts/build_ipa.sh"
  ERRORS=$((ERRORS + 1))
else
  if [ ! -x "scripts/build_ipa.sh" ]; then
    echo "⚠️ Warning: scripts/build_ipa.sh is not executable, fixing permissions..."
    chmod +x scripts/build_ipa.sh
  fi
  if ! bash -n scripts/build_ipa.sh; then
    echo "❌ scripts/build_ipa.sh has bash syntax errors"
    ERRORS=$((ERRORS + 1))
  else
    echo "✅ scripts/build_ipa.sh syntax is valid and executable"
  fi
fi

# 2. Verify .github/workflows/build.yml
WORKFLOW=".github/workflows/build.yml"
if [ ! -f "$WORKFLOW" ]; then
  echo "❌ Missing $WORKFLOW"
  ERRORS=$((ERRORS + 1))
else
  # Check for Node 20 deprecation triggers (ensure actions are pinned to v4.2.2 / v4.6.1 or modern)
  if grep -q "actions/checkout@v2" "$WORKFLOW" || grep -q "actions/checkout@v3" "$WORKFLOW"; then
    echo "❌ $WORKFLOW uses deprecated checkout action"
    ERRORS=$((ERRORS + 1))
  fi
  if grep -q "actions/upload-artifact@v2" "$WORKFLOW" || grep -q "actions/upload-artifact@v3" "$WORKFLOW"; then
    echo "❌ $WORKFLOW uses deprecated upload-artifact action"
    ERRORS=$((ERRORS + 1))
  fi
  # Verify concurrency group exists to prevent runner bottlenecking
  if ! grep -q "concurrency:" "$WORKFLOW"; then
    echo "❌ $WORKFLOW is missing concurrency configuration"
    ERRORS=$((ERRORS + 1))
  fi
  # Verify exactly one unsigned IPA artifact is uploaded
  IPA_UPLOADS=$(grep -c "path:.*\.ipa" "$WORKFLOW" || true)
  if [ "$IPA_UPLOADS" -ne 1 ]; then
    echo "❌ $WORKFLOW must upload exactly 1 unsigned IPA artifact (found $IPA_UPLOADS)"
    ERRORS=$((ERRORS + 1))
  else
    echo "✅ Exactly 1 unsigned IPA artifact configured in $WORKFLOW"
  fi
  # 2b. Verify XcodeGen download is unzipped in workflow
  if grep -q "xcodegen.zip" "$WORKFLOW" && ! grep -q "unzip.*xcodegen\.zip" "$WORKFLOW"; then
    echo "❌ $WORKFLOW downloads xcodegen.zip without unzipping it"
    ERRORS=$((ERRORS + 1))
  fi
  # 2c. Prevent queued runs from self-cancelling before starting
  if grep -q "cancel-in-progress: true" "$WORKFLOW"; then
    echo "❌ $WORKFLOW enables cancel-in-progress: true which can cancel queued IPA builds before starting"
    ERRORS=$((ERRORS + 1))
  fi
  # 2d. Ensure workflow does not target retired macos-14 runner
  if grep -q "runs-on: macos-14" "$WORKFLOW"; then
    echo "❌ $WORKFLOW targets retired macos-14 runner (causes immediate cancellation)"
    ERRORS=$((ERRORS + 1))
  fi
  # 2e. Ensure GitHub Release publishing has write permission and release command
  if ! grep -q "contents: write" "$WORKFLOW"; then
    echo "❌ $WORKFLOW needs 'contents: write' permission to publish GitHub Releases"
    ERRORS=$((ERRORS + 1))
  fi
  if ! grep -q "gh release create" "$WORKFLOW"; then
    echo "❌ $WORKFLOW is missing GitHub Release creation step"
    ERRORS=$((ERRORS + 1))
  fi
  if ! grep -q "xcodebuild test" "$WORKFLOW"; then
    echo "❌ $WORKFLOW is missing automated xcodebuild test execution step"
    ERRORS=$((ERRORS + 1))
  fi
  echo "✅ $WORKFLOW conforms to modern CI standards"
fi

# 3. Verify project.yml and build_ipa.sh safeguards
if [ ! -f "project.yml" ]; then
  echo "❌ Missing project.yml"
  ERRORS=$((ERRORS + 1))
else
  # Verify manual ad-hoc signing is specified so unsigned builds succeed without certs
  if ! grep -q "CODE_SIGNING_ALLOWED: YES" project.yml; then
    echo "❌ project.yml does not allow ad-hoc code signing"
    ERRORS=$((ERRORS + 1))
  fi
  if ! grep -q "AD_HOC_CODE_SIGNING_ALLOWED: YES" project.yml; then
    echo "❌ project.yml does not allow ad-hoc code signing"
    ERRORS=$((ERRORS + 1))
  fi
  if ! grep -q "MovementVerificationEngine.swift" project.yml; then
    echo "❌ project.yml does not include MovementVerificationEngine.swift in LocusTests"
    ERRORS=$((ERRORS + 1))
  fi
  echo "✅ project.yml signing and target configuration verified"
fi

if [ -f "scripts/build_ipa.sh" ]; then
  if grep -q "xcodegen_bin" scripts/build_ipa.sh; then
    echo "❌ scripts/build_ipa.sh contains broken xcodegen_bin fallback"
    ERRORS=$((ERRORS + 1))
  fi
  if grep -q "Existing Locus\.xcodeproj will be used" scripts/build_ipa.sh; then
    echo "❌ scripts/build_ipa.sh silently falls back to stale Locus.xcodeproj"
    ERRORS=$((ERRORS + 1))
  fi
  if grep -q "sort -V" scripts/build_ipa.sh || grep -q "sort -V" "$WORKFLOW"; then
    echo "❌ Detected non-portable GNU 'sort -V' (unsupported on macOS BSD sort)"
    ERRORS=$((ERRORS + 1))
  fi
fi

# 4. Verify critical app assets & widget extensions
if [ ! -f "Locus/Resources/Info.plist" ]; then
  echo "❌ Missing Locus/Resources/Info.plist"
  ERRORS=$((ERRORS + 1))
fi
if [ ! -f "Vendor/idevice/idevice.h" ]; then
  echo "❌ Missing Vendor/idevice/idevice.h"
  ERRORS=$((ERRORS + 1))
fi
if [ ! -f "LocusWidgets/LocusWidgetBundle.swift" ]; then
  echo "❌ Missing LocusWidgets/LocusWidgetBundle.swift for Live Activities"
  ERRORS=$((ERRORS + 1))
fi
if [ ! -f "Locus/Support/LocusBackupManager.swift" ]; then
  echo "❌ Missing Locus/Support/LocusBackupManager.swift for Profile Transfer"
  ERRORS=$((ERRORS + 1))
fi
if [ ! -f "LocusTests/MovementVerificationTests.swift" ]; then
  echo "❌ Missing LocusTests/MovementVerificationTests.swift"
  ERRORS=$((ERRORS + 1))
fi

# 5. Verify Swift source code sanity checks (preventing build breakages)
if grep -rn "glassEffect" Locus/ >/dev/null 2>&1; then
  echo "❌ Detected uncompilable glassEffect API call in Locus/"
  ERRORS=$((ERRORS + 1))
fi
if grep -rn "setTravelMode(" Locus/ >/dev/null 2>&1 && ! grep -rn "func setTravelMode(" Locus/ >/dev/null 2>&1; then
  echo "❌ Detected setTravelMode call without method definition"
  ERRORS=$((ERRORS + 1))
fi
if grep -rn "\.coordinate\.clCoordinate" Locus/ >/dev/null 2>&1; then
  echo "❌ Detected invalid .coordinate.clCoordinate call on CLLocationCoordinate2D"
  ERRORS=$((ERRORS + 1))
fi
if grep -rn "public struct SpoofSessionSnapshot" Locus/ >/dev/null 2>&1; then
  echo "❌ Detected public struct using internal types in SpoofSessionSnapshot"
  ERRORS=$((ERRORS + 1))
fi
if grep -rn -A3 "beginBackgroundTask(" Locus/ | grep -q "self?\.end" && ! grep -rn -A3 "beginBackgroundTask(" Locus/ | grep -q "@MainActor"; then
  echo "❌ Detected beginBackgroundTask handler calling @MainActor method without Task { @MainActor }"
  ERRORS=$((ERRORS + 1))
fi
echo "✅ Swift source code sanity verified"

if [ "$ERRORS" -gt 0 ]; then
  echo "❌ Integrity check failed with $ERRORS error(s)."
  exit 1
fi

echo "✅ All IPA builder and project safeguards verified successfully."
exit 0
