// Freestanding Linux/aarch64 fixture: prepare ONLY in a disposable writable
// fakefs root, then run check with the root-write grant disabled. No libc.
// gcc -nostdlib -static -O2 -fno-builtin -fno-stack-protector -no-pie ...
typedef unsigned long word;
static long call(long nr, word a, word b, word c, word d, word e, word f) {
  register word x0 __asm__("x0") = a, x1 __asm__("x1") = b;
  register word x2 __asm__("x2") = c, x3 __asm__("x3") = d;
  register word x4 __asm__("x4") = e, x5 __asm__("x5") = f;
  register word x8 __asm__("x8") = nr;
  __asm__ volatile("svc 0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x8) : "memory", "cc");
  return x0;
}
static void end(int code) {
  call(93, code, 0, 0, 0, 0, 0);
  __builtin_unreachable();
}
static const char path[] = "/mmap-shared-ro-fixture";
static long map(word addr, word size, word prot, word flags, long fd, word off) {
  return call(222, addr, size, prot, flags, fd, off);
}
static long protect(word addr, word size, word prot) {
  return call(226, addr, size, prot, 0, 0, 0);
}
static int prepare(void) {
  // O_EXCL: never overwrite an existing root file, even in a disposable root.
  long fd = call(56, -100, (word)path, 1 | 64 | 128, 0600, 0, 0);
  if (fd < 0) return 1;
  if (call(46, fd, 8192, 0, 0, 0, 0)) return 2;
  char marks[] = {41, 83};
  if (call(68, fd, (word)&marks[0], 1, 0, 0, 0) != 1 ||
      call(68, fd, (word)&marks[1], 1, 4096, 0, 0) != 1) return 3;
  return call(57, fd, 0, 0, 0, 0, 0) ? 4 : 0;
}
static int wait_child(long child, int signal) {
  int status = 0;
  if (call(260, child, (word)&status, 0, 0, 0, 0) != child) return 0;
  return signal ? (status & 127) == signal : status == 0;
}
static int confined(const char *name) {
  long fd = call(56, -100, (word)name, 2 | 64 | 512, 0600, 0, 0);
  if (fd < 0 || call(46, fd, 4096, 0, 0, 0, 0)) return 0;
  // Root's narrow RO exception must not enable host-backed shared mappings.
  int ok = map(0, 4096, 1, 1, fd, 0) == -95 &&
           map(0, 4096, 3, 1, fd, 0) == -95;
  if (call(57, fd, 0, 0, 0, 0, 0)) return 0;
  return ok;
}
static int check(void) {
  // Detect an accidentally writable harness instead of giving false assurance.
  long denied = call(56, -100, (word)path, 2, 0, 0, 0);
  if (denied != -30 && denied != -13) return 10;
  long fd = call(56, -100, (word)path, 0, 0, 0, 0); // O_RDONLY
  if (fd < 0) return 11;
  long shared = map(0, 8192, 1, 1, fd, 0);
  if (shared < 0) return 12;
  volatile char *p = (volatile char *)shared;
  if (p[0] != 41 || p[4096] != 83 || p[4097]) return 13;
  long offset = map(0, 4096, 1, 1, fd, 4096);
  if (offset < 0 || *(volatile char *)offset != 83) return 14;
  long writable = map(0, 4096, 3, 1, fd, 0);
  // fd access checks may reject before the readonly fakefs mount check.
  if (writable != -13 && writable != -30) return 15;
  long private = map(0, 4096, 3, 2, fd, 0);
  if (private < 0) return 16;
  *(volatile char *)private = 99;
  char original = 0;
  if (call(67, fd, (word)&original, 1, 0, 0, 0) != 1 ||
      original != 41 || p[0] != 41) return 17;

  // A readable anonymous page precedes the protected shared page. Rejecting
  // the second page must not leave the first writable (preflight whole range).
  long range = map(0, 8192, 1, 2 | 32, -1, 0);
  if (range < 0 || map(range + 4096, 4096, 1, 1 | 16, fd, 0) != range + 4096)
    return 18;
  if (call(57, fd, 0, 0, 0, 0, 0)) return 19;
  if (protect(shared, 8192, 3) != -13) return 20; // survives close
  if (protect(shared, 8192, 0)) return 21;
  if (protect(shared, 8192, 3) != -13) return 22; // survives PROT_NONE
  if (protect(shared, 8192, 1) || p[4096] != 83) return 23;
  if (protect(range, 8192, 3) != -13) return 24;
  long child = call(220, 17, 0, 0, 0, 0, 0); // clone(SIGCHLD) = fork
  if (child < 0) return 25;
  if (!child) {
    *(volatile char *)range = 7;
    end(99); // must die with SIGSEGV, not silently gain write access
  }
  if (!wait_child(child, 11)) return 26;
  child = call(220, 17, 0, 0, 0, 0, 0);
  if (child < 0) return 27;
  if (!child) {
    if (p[0] != 41 || p[4096] != 83) end(1);
    if (protect(shared, 8192, 3) != -13) end(2);
    if (protect(shared, 8192, 0) || protect(shared, 8192, 3) != -13) end(3);
    end(0);
  }
  if (!wait_child(child, 0)) return 28;
  // Replacing the mapping must clear metadata, not poison this address forever.
  if (map(shared, 4096, 3, 2 | 16 | 32, -1, 0) != shared) return 29;
  if (protect(shared, 4096, 0) || protect(shared, 4096, 3)) return 32;
  p[0] = 57;
  if (p[0] != 57 || p[4096] != 83) return 30;
  if (!confined("/workspace/shared-ro-confined-file") ||
      !confined("/tmp/shared-ro-confined-file")) return 31;
  return 0;
}
// Assembly entry preserves the initial Linux stack, and works with GCC/clang.
__asm__(".text\n.global _start\n_start:\nmov x0, sp\nbl entry\n");
__attribute__((used)) void entry(word *stack) {
  char **argv = (char **)(stack + 1);
  int code = 64;
  if (stack[0] == 2 && argv[1][0] == 'p') code = prepare();
  if (stack[0] == 2 && argv[1][0] == 'c') code = check();
  end(code);
}
