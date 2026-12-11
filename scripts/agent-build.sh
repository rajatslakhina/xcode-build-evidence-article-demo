#!/bin/zsh
# Run an xcodebuild build, test, archive or analyze command from your project folder, keep the
# full log on disk, and print only the evidence packet. Other actions (-list, -showBuildSettings)
# print no success marker and read as unknown. Exit status: 0 succeeded, 1 failed, 2 unknown (from the packet,
# or the tool itself failed), 64 setup problem. Add build/ to your .gitignore. Set EVIDENCE_BUDGET (bytes, at least 256;
# default 1024) to change the packet limit.
#
#   export EVIDENCE_REPO=~/src/xcode-build-evidence-article-demo
#   "$EVIDENCE_REPO/scripts/agent-build.sh" -scheme MyApp -destination 'generic/platform=iOS Simulator' build
set -u
[[ -n ${EVIDENCE_REPO:-} ]] || { echo "agent-build: set EVIDENCE_REPO to your clone of this repo" >&2; exit 64; }
[[ -f $EVIDENCE_REPO/Package.swift ]] || { echo "agent-build: $EVIDENCE_REPO is not a clone of this repo" >&2; exit 64; }
# -quiet drops xcodebuild's success line, so the packet could never say "succeeded".
for arg in "$@"; do
  [[ $arg == -quiet ]] && { echo "agent-build: don't pass -quiet; the packet needs xcodebuild's own markers" >&2; exit 64; }
done

budget=${EVIDENCE_BUDGET:-1024}
[[ $budget == <-> ]] && (( budget >= 256 )) || { echo "agent-build: EVIDENCE_BUDGET must be a whole number of bytes, at least 256" >&2; exit 64; }

# Build the tool in release mode. Up to date, this is a quick no-op; after a `git pull` it
# rebuilds, so the parser rules never go stale. Its output goes to a file, not to the agent;
# on failure the last 20 lines go to stderr.
mkdir -p "$EVIDENCE_REPO/.build" || exit 64
tool_log="$EVIDENCE_REPO/.build/agent-build-tool.log"
swift build -c release --package-path "$EVIDENCE_REPO" --product build-evidence > "$tool_log" 2>&1 \
  || { tail -20 "$tool_log" >&2 2>/dev/null; exit 64; }
bin_dir=$(swift build -c release --package-path "$EVIDENCE_REPO" --product build-evidence --show-bin-path) || exit 64
tool="$bin_dir/build-evidence"
[[ -x $tool ]] || { echo "agent-build: $tool was not built" >&2; exit 64; }

mkdir -p build/logs
# The process id keeps parallel agents in one folder from writing to the same file.
log="build/logs/xcodebuild-$(date +%Y%m%d-%H%M%S)-$$.log"
xcodebuild "$@" > "$log" 2>&1
xcodebuild_status=$?

packet=$("$tool" "$log" --budget "$budget" --root "$PWD")
packet_status=$?

# Any other status means the tool itself failed (a crash, say); never pass that on as a verdict.
if (( packet_status != 0 && packet_status != 1 && packet_status != 2 )); then
  echo "! build-evidence exited $packet_status without a packet; xcodebuild exited $xcodebuild_status. Read the full log: $log"
  exit 2
fi

# xcodebuild's exit status is ground truth: never exit 0 when it failed. The warning goes first,
# so an agent reading only the top of the output sees it.
if (( xcodebuild_status != 0 && packet_status == 0 )); then
  echo "! xcodebuild exited $xcodebuild_status, but the log read as succeeded. Read the full log."
  print -r -- "$packet"
  exit 1
fi
# The reverse disagreement (xcodebuild says yes, the log reads as failed) happens with
# -retry-tests-on-failure: a test that failed and then passed on retry still printed its failure.
# Neither side can be trusted alone, so report unknown (2) and say why.
if (( xcodebuild_status == 0 && packet_status == 1 )); then
  echo "! xcodebuild exited 0, but the log read as failed (a test that passed on retry, or a tool printing \"error:\"). Read the full log."
  print -r -- "$packet"
  exit 2
fi
print -r -- "$packet"
exit $packet_status
