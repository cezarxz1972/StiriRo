#!/bin/zsh
# Runs the unit tests. The Command Line Tools' swift-build sometimes fails to load the
# swift-testing macro plugin right after source changes ("plugin for module 'TestingMacros'
# not found"); retrying the same command succeeds, so we retry up to three times.
cd "${0:A:h}/.." || exit 1
for attempt in 1 2 3; do
  swift test "$@" && exit 0
  echo "Attempt $attempt failed; retrying (known toolchain macro-plugin flake)…" >&2
done
exit 1
