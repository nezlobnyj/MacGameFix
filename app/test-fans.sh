#!/bin/bash
# Check installer failures without launchctl, root, or SMC access.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT

clang -Wall -Wextra -I "$HERE/fans" -x c - -framework IOKit -o "$TEST_DIR/check" <<'C'
#define main fan_helper_main
#include "mgf-fans.c"
#undef main
#include <assert.h>

int main(void) {
  pid_t pid = fork();
  if (pid == 0) _exit(0);
  assert(child_exit_status(pid) == 0);

  pid = fork();
  if (pid == 0) _exit(7);
  assert(child_exit_status(pid) == 7);

  pid = fork();
  if (pid == 0) {
    raise(SIGKILL);
    _exit(0);
  }
  assert(child_exit_status(pid) == -1);
  return 0;
}
C
"$TEST_DIR/check"

clang "$HERE/fans/mgf-fans.c" -framework IOKit -o "$TEST_DIR/helper"
mkdir "$TEST_DIR/prefix"
LONG_PART="$(printf '%1100s' '' | tr ' ' x)"
if MGF_FANS_PREFIX="$TEST_DIR/prefix/$LONG_PART" "$TEST_DIR/helper" --install >"$TEST_DIR/output" 2>&1; then
  echo "oversized install prefix was accepted" >&2
  exit 1
fi
grep -q 'path is too long' "$TEST_DIR/output"
[ -z "$(ls -A "$TEST_DIR/prefix")" ]
echo "Fan helper exit status and oversized prefix checks passed."
