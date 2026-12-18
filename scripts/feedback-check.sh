#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
report="$RUNNER_TEMP/feedback-report"
result="$RUNNER_TEMP/feedback.xcresult"
mkdir "$report"
status=0
summary() { tee -a "$report/results.txt" "$GITHUB_STEP_SUMMARY"; }

if ! python3 scripts/check-localizations.py | summary; then
  echo 'Localization check failed.' | summary
  status=1
fi

cleanup() {
  for pid in "${fixture_pid:-}" "${receiver_pid:-}"; do
    [[ -n "$pid" ]] || continue
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  if [[ -n "${device:-}" ]]; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device" || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

device=$(xcrun simctl create 'Homem feedback QA' com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro)
xcrun simctl bootstatus "$device" -b
python3 scripts/fixture-server.py >/dev/null 2>&1 &
fixture_pid=$!
python3 scripts/feedback-receiver.py >"$RUNNER_TEMP/receiver.log" 2>&1 &
receiver_pid=$!
wait_for_fixture() {
  for attempt in {1..30}; do
    kill -0 "$fixture_pid" "$receiver_pid"
    if nc -z 127.0.0.1 "$1"; then return 0; fi
    sleep 0.3
  done
  echo "Local fixture unavailable on $1" | summary
  return 1
}
wait_for_fixture 18765
wait_for_fixture 18769

# Do not forward XCTest output, request bodies, assertions or diagnostic bundles.
log="$RUNNER_TEMP/feedback-test.log"
if ! xcodebuild test -project Homem.xcodeproj -scheme Homem -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
  -derivedDataPath "$RUNNER_TEMP/DerivedData" -resultBundlePath "$result" \
  -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile -collect-test-diagnostics never CODE_SIGN_IDENTITY=- \
  -only-testing:HomemTests/FeedbackTests \
  -only-testing:HomemUITests/HomemUITests/testFeedbackCancelDiscardsDraft \
  -only-testing:HomemUITests/HomemUITests/testFeedbackRetryWithFourImages >"$log" 2>&1; then
  echo 'Simulator build or test failed.' | summary
  grep -E '(\.swift:[0-9]+:([0-9]+:)? error:|xcodebuild: error:|Testing failed:|^Test Case .*failed|^error:| [Ee]rror: .*(package|dependency))' "$log" | cut -c1-400 | sort -u | summary || true
  status=1
fi

# Keep the raw export private to this runner. Only copy PNGs from the two selected UI cases.
xcrun xcresulttool get test-results summary --path "$result" >"$RUNNER_TEMP/counts.json"
xcrun xcresulttool export attachments --path "$result" --output-path "$RUNNER_TEMP/attachments" >/dev/null
python3 - "$RUNNER_TEMP" "$report" <<'PY' | summary
import json, re, shutil, sys
from pathlib import Path

work, report = map(Path, sys.argv[1:])
counts = json.loads((work / 'counts.json').read_text())
passed, failed, skipped = (int(counts[k]) for k in ('passedTests', 'failedTests', 'skippedTests'))
print(f'Feedback (8 unit + 2 UI expected): {passed} passed, {failed} failed, {skipped} skipped.')
source = work / 'attachments'
shots = 0
for test in json.loads((source / 'manifest.json').read_text()):
    case = re.search(r'\bHomemUITests\b.*\btestFeedback(CancelDiscardsDraft|RetryWithFourImages)\b', test['testIdentifier'])
    if not case:
        continue
    for item in test['attachments']:
        name = item.get('suggestedHumanReadableName', '')
        if not re.search(r'Feedback-0[1-6]-', name, re.I):
            continue
        image = source / item['exportedFileName']
        if image.is_symlink() or image.resolve().parent != source.resolve():
            raise SystemExit('Unexpected screenshot path')
        with image.open('rb') as data:
            if data.read(8) != b'\x89PNG\r\n\x1a\n':
                raise SystemExit('Unexpected screenshot format')
        shots += 1
        shutil.copyfile(image, report / f'feedback-{case[1]}-{shots:02}.png')
print(f'Synthetic UI screenshots: {shots}.')
receiver=(work/'receiver.log').read_text()
accepted=re.findall(r'Validated synthetic text and 4 distinct JPEGs; sha256=([a-f0-9]{64}) HTTP (\d+)', receiver)
print('Local receiver responses:', [code for digest,code in accepted])
if len(accepted)!=2 or accepted[0][0]!=accepted[1][0] or [x[1] for x in accepted]!=['503','201']:
    raise SystemExit('Did not observe matching localhost failure and retry')
if (passed, failed, skipped) != (10, 0, 0) or shots<6:
    raise SystemExit('Expected ten passing tests and retained UI screenshots')
PY
exit "$status"
