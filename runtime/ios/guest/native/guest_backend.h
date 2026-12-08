#ifndef DSH_GUEST_BACKEND_H
#define DSH_GUEST_BACKEND_H
#include <stddef.h>
#include <stdint.h>

// Trusted embedding API, not an authorization boundary. The caller must only
// supply approved workspace/temp roots and its complete protected-path set.
// All returned errors are positive host errno values. Apple is unverified.
enum dsh_guest_state { DSH_GUEST_COLD, DSH_GUEST_READY,
                       DSH_GUEST_RUNNING, DSH_GUEST_QUARANTINED };
struct dsh_guest_options {
  const char *root; // installed fakefs container: contains data/ and meta.db
  const char *const *protected_paths;
  size_t protected_count;
};
struct dsh_guest_request {
  const char *const *argv;
  size_t argc;
  const char *const *env; // KEY=value; no host environment inheritance
  size_t envc;
  const char *cwd; // normalized guest path under /workspace
  const char *workspace;
  const char *temporary;
  int workspace_readonly; // 0 or 1: workspace only; controlled tmp remains writable
};
struct dsh_guest_result {
  int exit_code; // decoded Linux wait status; 128 + signal for signalled task
  int abandoned; // outputs intentionally discarded, never a successful ACK
  int resources_settled;
};
// Output borrowed only for callback duration. At most one in-flight chunk per
// stream. Callback implements backpressure and returns ECANCELED on abandonment.
// It must wake on Env disposal; it must never call JS off the Node loop thread.
typedef int (*dsh_guest_output)(void *, int stream, uint64_t end_offset,
                              const void *, size_t);
// All strings are consumed/copied synchronously. start failure guarantees no
// callback can subsequently borrow context; after success wait governs release.
int dsh_guest_initialize(const struct dsh_guest_options *);
int dsh_guest_begin_install_change(void);
void dsh_guest_end_install_change(void);
// Process-wide exclusion for trusted external-scope access, not authorization.
// Returns 0 in COLD or settled READY, or EBUSY if a job, quarantine, or either
// lease prevents acquisition. While held, initialize, start, crash resume and
// install-change begin return EBUSY for valid calls. Pair each successful begin
// with exactly one end; do not call end after a failed begin. This neither
// mounts host directories nor permits changes to the guest installation.
int dsh_guest_begin_external_access(void);
void dsh_guest_end_external_access(void);

// Trusted native provider only; no guest request fields for external mounts.
#define DSH_GUEST_EXTERNAL_MAX 10
struct dsh_guest_external_entry {
  int fd; // borrowed original directory FD, never a path or a JS value
  const char *alias; // ASCII alphanumeric first, then alphanumeric or ._-, max 64 bytes
  int writable; // 0 or 1; also subject to workspace_readonly
};
typedef void (*dsh_guest_external_release)(void *lease);
typedef int (*dsh_guest_external_acquire)(void *context,
    struct dsh_guest_external_entry *entries, size_t capacity, size_t *count,
    void **lease, dsh_guest_external_release *release);
// Acquire is synchronous during start. On positive errno it owns all cleanup;
// on success it must return a non-null lease/release pair for a nonempty result.
// Entry FDs and strings remain valid until release (backend duplicates FDs and
// copies aliases). A settled task releases once; quarantine may retain the lease
// until process exit. Both callbacks run under the native gate and may not
// reenter this API or wait for work that can be waiting on the gate.
// Register in COLD or settled READY without either access lease; NULL/NULL
// unregisters. The provider context must remain valid until replaced/unregistered.
int dsh_guest_set_external_provider(dsh_guest_external_acquire, void *context);
// directory is the trusted dsh-guest installation base (parent of rootfs).
// An interrupted task suspends new kernel entry with EOWNERDEAD. This includes
// process termination/jetsam, not only a proved kernel crash. No task data is
// stored. Queries never initialize the kernel; absent directories are clear.
int dsh_guest_crash_status(const char *directory, int *suspended);
// Explicit user action only. Does not restart/reset the kernel; RUNNING,
// QUARANTINED or either lease returns EBUSY. Refresh the engine's
// startup snapshot after success. Returns positive host errno on failure.
int dsh_guest_crash_resume(const char *directory);
int dsh_guest_start(const struct dsh_guest_request *, dsh_guest_output, void *,
                    uint64_t *job_id);
// Same start contract; trusted monotonic activity clock is borrowed until wait
// succeeds (or retained with the quarantined context). NULL selects wall time.
int dsh_guest_start_with_clock(const struct dsh_guest_request *, dsh_guest_output,
    void *, uint64_t *, double (*now_ms)(void *), void *clock_context);
// Legacy start entry points always keep the persistent root read-only.
// Only a trusted caller with a separate per-call system-disk grant may pass 1.
// root_writable must be 0 or 1; workspace permission remains independent.
int dsh_guest_start_with_permissions(const struct dsh_guest_request *,
    dsh_guest_output, void *, uint64_t *, int root_writable,
    double (*now_ms)(void *), void *clock_context);
int dsh_guest_stdin_write(uint64_t, const void *, size_t, size_t *written);
int dsh_guest_stdin_close(uint64_t);
int dsh_guest_ack(uint64_t, int stream, uint64_t end_offset);
// Sends TERM now, escalates to KILL after 200 ms; stale ids cannot hit a new job.
int dsh_guest_cancel(uint64_t);
int dsh_guest_kill(uint64_t);
// Caller first wakes its blocked output callbacks to return ECANCELED. Marks
// dropped output separately from ACK, closes stdin and requests cancellation.
int dsh_guest_abandon(uint64_t);
// Only one native coordinator calls wait. Normal tasks have no total time limit.
// timeout_ms starts at cancel/abandon, in the captured activity-clock domain
// (monotonic elapsed time for original start), and must be >= 200 ms.
// Never run on the JS loop/cleanup thread. Timeout quarantines this kernel.
// On success no callback uses context again. On failure caller retains context:
// it may still be borrowed by quarantined native threads, independent of Env.
int dsh_guest_wait(uint64_t, unsigned timeout_ms, struct dsh_guest_result *);
enum dsh_guest_state dsh_guest_status(void);
// One process-wide kernel, sequential reuse. EBUSY rejects concurrent start.
// There is no kernel destroy/reinitialize API; quarantine requires App restart.
#endif
