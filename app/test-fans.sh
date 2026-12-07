#!/bin/bash
# Check installer failures without launchctl, root, or SMC access.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT

clang -Wall -Wextra -I "$HERE/fans" -x c - -framework IOKit -o "$TEST_DIR/check" <<'C'
#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include <string.h>

static unsigned char mock_fnum = 2;
static unsigned char mock_f0md = 3;
static unsigned char mock_f1md = 3;
static unsigned char mock_ftst = 0;

static uint32_t mock_k4(const char *s) {
  return ((uint32_t)(unsigned char)s[0] << 24) | ((uint32_t)(unsigned char)s[1] << 16)
    | ((uint32_t)(unsigned char)s[2] << 8) | (unsigned char)s[3];
}

static kern_return_t mock_smc_call(mach_port_t conn, uint32_t selector,
                                   const void *in_ptr, size_t in_size,
                                   void *out_ptr, size_t *out_size) {
  (void)conn; (void)selector; (void)in_size; (void)out_size;
  struct {
    uint32_t key;
    struct { char major, minor, build, reserved[1]; uint16_t release; } vers;
    struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } plimit;
    struct { uint32_t dataSize, dataType; char dataAttributes; } keyInfo;
    char result, status, data8;
    uint32_t data32;
    char bytes[32];
  } in, *out = out_ptr;
  memcpy(&in, in_ptr, sizeof in);
  memset(out, 0, sizeof *out);

  unsigned char *slot = NULL;
  if (in.key == mock_k4("FNum")) slot = &mock_fnum;
  else if (in.key == mock_k4("F0Md")) slot = &mock_f0md;
  else if (in.key == mock_k4("F1Md")) slot = &mock_f1md;
  else if (in.key == mock_k4("Ftst")) slot = &mock_ftst;
  if (!slot) { out->result = 1; return 0; }

  if (in.data8 == 9) {
    out->keyInfo.dataSize = 1;
    return 0;
  }
  if (in.data8 == 5) {
    out->bytes[0] = (char)*slot;
    return 0;
  }
  if (in.data8 == 6) {
    if ((in.key == mock_k4("F0Md") || in.key == mock_k4("F1Md")) && mock_ftst == 0) {
      out->result = 1;
      return 0;
    }
    *slot = (unsigned char)in.bytes[0];
    return 0;
  }
  out->result = 1;
  return 0;
}

#define IOConnectCallStructMethod mock_smc_call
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

  // Idle Apple Silicon state: F0Md/F1Md == 3, Ftst == 0 (writes to F<i>Md would be rejected).
  mock_f0md = 3; mock_f1md = 3; mock_ftst = 0;
  assert(set_auto() == 1);

  // Forced state: F0Md/F1Md == 1, Ftst == 1 -> restores 0 and clears Ftst.
  mock_f0md = 1; mock_f1md = 1; mock_ftst = 1;
  assert(set_auto() == 1);
  assert(mock_f0md == 0 && mock_f1md == 0 && mock_ftst == 0);

  // Stuck forced state with Ftst == 0: write is refused and mode stays 1.
  mock_f0md = 1; mock_f1md = 3; mock_ftst = 0;
  assert(set_auto() == 0);

  // Foreground / background PID matching.
  GamePID tree[3] = {
    { .pid = 100, .parent = 1, .sec = 1, .usec = 0 },
    { .pid = 200, .parent = 100, .sec = 1, .usec = 0 },
    { .pid = 300, .parent = 1, .sec = 1, .usec = 0 },
  };
  assert(pid_is_backgrounded(200, 0, tree, 3) == 0);   // unknown frontmost -> fail-safe foreground
  assert(pid_is_backgrounded(200, 200, tree, 3) == 0); // exact match -> foreground
  assert(pid_is_backgrounded(200, 100, tree, 3) == 0); // ancestor frontmost -> foreground
  assert(pid_is_backgrounded(100, 200, tree, 3) == 0); // child frontmost -> foreground
  assert(pid_is_backgrounded(200, 300, tree, 3) == 1); // unrelated app frontmost -> background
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
