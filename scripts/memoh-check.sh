#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

lane=${1:-}
fixture_pid=''
device=''
destination=''
case "$lane" in
  iPhone)
    selectors=(
      HomemTests/ChatHistoryTests
      HomemTests/TranscriptPositionTests
      HomemUITests/HomemUITests/testMemohFind
    ) ;;
  iPhoneReading) selectors=(HomemUITests/HomemUITests/testMemohRead HomemUITests/HomemUITests/testMemohJump) ;;
  iPad) selectors=(HomemTests/TranscriptPositionTests HomemUITests/HomemUITests/testMemohRecover) ;;
  iPadRefresh) selectors=(HomemUITests/HomemUITests/testMemohRefresh) ;;
  iPadSplit) selectors=(HomemUITests/HomemUITests/testMemohSplit HomemUITests/HomemUITests/testMemohSplitLarge) ;;
  Before) selectors=(HomemUITests/HomemUITests/testMemohBaseline) ;;
  HomemMac)    destination='platform=macOS' ;;
  HomemVision) destination='generic/platform=visionOS' ;;
  *) echo 'Unrecognized verification lane.' >&2; exit 2 ;;
esac

# Only results.txt and selected PNGs leave this machine. Never stream tool output.
temp=${RUNNER_TEMP:-$(mktemp -d "${TMPDIR:-/tmp}/memoh.XXXXXXXX")}
report="$temp/memoh-report"
mkdir "$report"
work=$(mktemp -d "$temp/memoh-work.XXXXXXXX")
exec 3>&1 >"$work/setup.log" 2>&1
summary() { tee -a "$report/results.txt" "${GITHUB_STEP_SUMMARY:-/dev/null}" >&3; }
status=0
stage='Xcode 27.2 verification'
cleanup() {
  local rc=$?
  if [[ -n "$fixture_pid" ]]; then
    kill "$fixture_pid" || true
    wait "$fixture_pid" || true
  fi
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device" || rc=1
  fi
  rm -rf "$work"
  if (( rc != 0 )); then echo "$lane: $stage failed." | summary; fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
xcodebuild -version | grep -Fx 'Xcode 27.2'
common=(-project Homem.xcodeproj -configuration Debug -derivedDataPath "$work/DerivedData"
        -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile DEVELOPMENT_TEAM=)

if [[ -n "$destination" ]]; then
  if [[ "$lane" == HomemVision ]]; then
    stage='visionOS SDK lookup'
    if ! xcrun --sdk xros --show-sdk-path >/dev/null 2>&1; then
      xcodebuild -downloadPlatform visionOS
    fi
    xcrun --sdk xros --show-sdk-path
  fi
  stage='unsigned Debug build'
  if xcodebuild build -quiet "${common[@]}" -scheme "$lane" -destination "$destination" \
       CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= >"$work/xcode.log" 2>&1; then
    echo "$lane: $stage passed." | summary
    exit 0
  fi
  status=1
else
  if [[ "$lane" == Before ]]; then
    stage='1.3 baseline selection'
    cd before-1.3
    [[ $(git rev-parse HEAD) == 26cc0d6fdb3df7ae9e7e7c06da115e38af6dc501 ]]
  elif [[ "$lane" == iPhone ]]; then
    if python3 -B scripts/check-localizations.py | summary; then
      echo 'Localizations passed.' | summary
    else
      echo 'Localizations failed.' | summary
      status=1
    fi
  fi

  # Start the isolated listener before the expensive simulator boot. Never
  # accept another process on the fixed loopback port, or expose its logs.
  stage='loopback fixture startup'
  python3 -B -u scripts/fixture-server.py >"$work/fixture.log" 2>&1 &
  fixture_pid=$!
  for attempt in {1..120}; do
    if ! kill -0 "$fixture_pid" 2>/dev/null; then
      reason=$(LC_ALL=C grep -Eo '^(SyntaxError|IndentationError|ImportError|ModuleNotFoundError|AttributeError|KeyError|NameError|OSError|TypeError|ValueError)' "$work/fixture.log" | sort -u || true)
      echo "Sample server exited before binding: ${reason:-other error}." | summary
      exit 1
    fi
    if grep -Fxq 'Homem fixture ready at http://127.0.0.1:18765' "$work/fixture.log"; then break; fi
    if (( attempt == 120 )); then echo 'Sample server not ready within 60 seconds.' | summary; exit 1; fi
    sleep 0.5
  done
  echo 'Isolated sample server ready.' | summary

  stage='dedicated simulator startup'
  model=com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro
  if [[ "$lane" == iPad* ]]; then
    xcrun simctl list devicetypes --json >"$work/models.json"
    model=$(python3 - "$work/models.json" <<'PY'
import json, re, sys
models = json.load(open(sys.argv[1]))['devicetypes']
pros = [m for m in models if m['name'].startswith('iPad Pro')]
def rank(model):
    size = re.search(r'(\d+(?:\.\d+)?)[- ]inch', model['name'])
    return (abs(float(size[1]) - 11) if size else 100, -model.get('minRuntimeVersion', 0))
print(min(pros, key=rank)['identifier'])
PY
    )
  fi
  device=$(xcrun simctl create "Homem Memoh $lane" "$model")
  defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool NO
  xcrun simctl bootstatus "$device" -b
  echo "Device: $model" | summary

  stage='simulator checks'
  only=()
  for selector in "${selectors[@]}"; do only+=("-only-testing:$selector"); done
  result="$work/tests.xcresult"
  if ! xcodebuild test "${common[@]}" -scheme Homem -destination "platform=iOS Simulator,id=$device" \
       -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 480 \
       -maximum-test-execution-time-allowance 600 -resultBundlePath "$result" -collect-test-diagnostics never \
       CODE_SIGN_IDENTITY=- "${only[@]}" 2>&1 | python3 -u -c '
import re, sys
# Emit only the selected scenario names, never UI values or runner diagnostics.
allowed = {name.rsplit("/", 1)[-1] for name in sys.argv[2:]}
with open(sys.argv[1], "wb") as private:
    for line in sys.stdin.buffer:
        private.write(line)
        found = re.search(rb"Test Case .*?\b(testMemoh\w+)\b.*? (started|passed|failed)\b", line)
        if found and found[1].decode() in allowed:
            print(found[1].decode(), found[2].decode())
' "$work/xcode.log" "${selectors[@]}" >&3; then
    status=1
  fi
  # Export even on failure. A missing summary must not prevent recovery of screenshots.
  if [[ -d "$result" ]]; then
    xcrun xcresulttool get test-results summary --path "$result" >"$work/counts.json" || status=1
    xcrun xcresulttool get test-results tests --path "$result" >"$work/tests.json" || status=1
    xcrun xcresulttool export attachments --path "$result" --output-path "$work/shots" || status=1
  fi
fi

# Print only known diagnostic categories, source locations and selected test identifiers.
# Assertions, UI descriptions, attachment manifests and the xcresult remain private.
python3 - "$work" "$report" "$lane" "${selectors[@]:-}" <<'PY' | summary
import json, re, shutil, sys
from pathlib import Path

work, report = map(Path, sys.argv[1:3])
lane = sys.argv[3]
expected = {s.split('/')[-1] for s in sys.argv[4:] if s}
if 'ChatHistoryTests' in expected:
    expected.update({'testPermissionIsNotACompletedToolResult', 'testCompletedReplySurvivesRefreshFailureAndNextRun', 'testFailedReplyRetainsErrorButNotAnUnfinishedAnswer',
                     'testReconnectTapIsNeverEnqueuedAndDoubleTapWritesOnlyOnce',
                     'testApprovalNeedsFreshSnapshotCurrentPermissionAndValidOption',
                     'testApprovalLocksBothActionsAndReplaysOnlyAfterMatchingSnapshot'})
if lane == 'iPad':
    expected.add('testLongJumpCoalescesIntermediateEstimatesAndFollowsSubsequentGrowth')
ui = {s for s in expected if s.startswith('testMemoh')}
phrases = ('cannot find', 'no such module', 'has no member', 'cannot convert', 'missing argument',
           'ambiguous use', 'does not conform', 'cannot infer', 'could not resolve package dependencies',
           'unable to find a destination', 'sdk not found', 'linker command failed', 'timed out',
           'failed to launch', 'assertion failed', 'not hittable')
errors = set()
with (work / 'xcode.log').open(errors='replace') as log:
    for line in log:
        if 'error:' not in line.lower() and not ('Test Case ' in line and 'failed' in line):
            continue
        case = re.search(r'\b(\w+Tests)[ ./]+(test[A-Za-z0-9_]+)\b', line)
        loc = re.search(r'\b([A-Za-z0-9_+-]{1,80}\.swift:\d+(?::\d+)?): (?:fatal )?error:', line)
        place = loc[1] if loc else 'Xcode'
        if case and (case[1] in expected or (case[1] == 'HomemUITests' and case[2] in ui)):
            place += f' {case[1]}/{case[2]} failed'
        reason = next((p for p in phrases if p in line.lower()), 'error')
        # Swift compiler diagnostics reference only source code in this public branch.
        if loc and not case and 'XCTAssert' not in line and 'XCTFail' not in line:
            text = line[loc.end():].strip()
            if re.fullmatch(r"[a-zA-Z0-9_ ()\[\].:;,+\-<>='?*!@&/]+", text) and len(text) <= 220 and '://' not in text:
                reason = text
        errors.add(f'{place}: {reason}')
for error in sorted(errors)[:40]:
    print(error)
if not expected:
    sys.exit(1)  # Only failed compile lanes reach this point.

def read(path, fallback):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return fallback

counts = read(work / 'counts.json', {})
passed, failed, skipped = (int(counts.get(key, 0)) for key in ('passedTests', 'failedTests', 'skippedTests'))
print(f'{lane}: {passed} passed, {failed} failed, {skipped} skipped.')
source = work / 'shots'
shots = 0
for test in read(source / 'manifest.json', []):
    case = re.search(r'\bHomemUITests\b.*\b(testMemoh\w*)\b', test.get('testIdentifier', ''))
    if not case or case[1] not in ui:
        continue
    for item in test['attachments']:
        name = item.get('suggestedHumanReadableName', '')
        label = re.search(r'Memoh-[A-Za-z0-9-]{1,72}', name)
        if label:
            stem = label[0].rstrip('-')
        else:
            continue
        image = source / item['exportedFileName']
        if image.is_symlink() or image.resolve().parent != source.resolve():
            continue
        with image.open('rb') as data:
            if data.read(8) != b'\x89PNG\r\n\x1a\n':
                continue
        shots += 1
        shutil.copyfile(image, report / f'{stem}-{shots:02}.png')
print(f'Synthetic UI screenshots: {shots}.')

# Xcode can silently ignore an unmatched -only-testing selector.
nodes = read(work / 'tests.json', {}).get('testNodes', [])
seen = set()
while nodes:
    node = nodes.pop()
    nodes.extend(node.get('children', []))
    if node.get('nodeType') == 'Test Case':
        test = re.search(r'\b(test[A-Za-z0-9_]+)\b', node.get('name', ''))
        if test and test[1] in expected and node.get('result') in {'Passed', 'Failed', 'Skipped'}:
            print(test[1] + ': ' + node['result'])
    seen.update(re.findall(r'\w+', node.get('nodeIdentifier', '') + ' ' + node.get('name', '')))
missing = expected - seen
if missing:
    print('Missing test selectors: ' + ', '.join(sorted(missing)))
if missing or not passed or failed or skipped or not shots:
    sys.exit(1)
PY
exit "$status"
