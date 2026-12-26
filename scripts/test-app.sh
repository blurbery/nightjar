#!/bin/bash
# Builds the app, runs every test on one simulator, and shows the result on the pull request as "Build and test".
# GitHub's Macs cost about ten times as much as its Linux machines, so this runs on your own Mac instead.
# Usage: scripts/test-app.sh [--no-post] [simulator name]. The default simulator is iPhone Duo.
set -euo pipefail
cd "$(dirname "$0")/.."
post=1
if [ "${1:-}" = --no-post ]; then post=0; shift; fi
device=${1:-iPhone Duo}

# The result belongs to one commit, so test exactly that commit.
unchanged() { [ "$(git rev-parse HEAD)" = "$commit" ] && [ -z "$(git status --porcelain)" ]; }
commit=$(git rev-parse HEAD)
if [ "$post" = 1 ]; then
  unchanged || { echo "Commit your changes first, or use --no-post to only see the result."; exit 1; }
  gh api "repos/{owner}/{repo}/commits/$commit" --silent || { echo "Push this commit first, or use --no-post to only see the result."; exit 1; }
fi

line=$(xcrun simctl list devices available | grep -F "    $device (" | head -1 || true)
[ -n "$line" ] || { echo "There is no simulator called $device."; exit 1; }
id=$(grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' <<< "$line")
# A simulator that is already running may be in use, and two test runs on one look like crashes.
if [[ "$line" != *"(Shutdown)"* ]]; then echo "$device is already running. Shut it down when nothing is using it, then try again."; exit 1; fi
trap 'xcrun simctl shutdown "$id" 2>/dev/null || true' EXIT

xcodegen generate --quiet
started=$SECONDS state=success
# Without this setting Xcode may copy the simulator to run tests side by side.
xcodebuild test -scheme OpalMail -destination "platform=iOS Simulator,id=$id" -parallel-testing-enabled NO \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 60 -quiet || state=failure
took="$(((SECONDS - started) / 60))m $(((SECONDS - started) % 60))s"
echo "Build and test on $device: $state in $took."

if [ "$post" = 1 ]; then
  unchanged || { echo "The files changed during the run, so the result was not posted."; exit 1; }
  gh api "repos/{owner}/{repo}/statuses/$commit" -f state="$state" -f context="Build and test" \
    -f description="$device on a Mac, $took" --silent || { echo "The result could not be posted."; exit 1; }
fi
[ "$state" = success ]
