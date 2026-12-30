/*
 * SPDX-FileCopyrightText: Copyright 2026 Dash0 Inc.
 * SPDX-License-Identifier: Apache-2.0
 *
 * Publishes an encoded ProcessContext message where a profiler outside the
 * process can read it, following OTEP 4719 (process context, format version 2).
 *
 * Only call Ruby C API functions the interpreter exports. Macros and inline
 * functions that read object layouts (RSTRING_PTR, RSTRING_LEN, ...) would tie
 * the binary to one Ruby version.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#ifndef PR_SET_VMA
#define PR_SET_VMA 0x53564d41
#endif
#ifndef PR_SET_VMA_ANON_NAME
#define PR_SET_VMA_ANON_NAME 0
#endif
#ifndef MFD_CLOEXEC
#define MFD_CLOEXEC 1U
#endif
#ifndef MFD_ALLOW_SEALING
#define MFD_ALLOW_SEALING 2U
#endif
#ifndef MFD_NOEXEC_SEAL
#define MFD_NOEXEC_SEAL 8U
#endif

#define CONTEXT_NAME "OTEL_CTX"
#define CONTEXT_VERSION 2

struct context_header {
  char signature[8];
  uint32_t version;
  uint32_t payload_size;
  uint64_t published_at_ns; /* 0 while the other fields are changing */
  uint64_t payload;
};

_Static_assert(sizeof(struct context_header) == 32, "OTEP 4719 header is 32 bytes");

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct context_header *header;
static void *payload;
static uint32_t payload_size;

static uint64_t now_ns(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_BOOTTIME, &ts) != 0) return 0;
  return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

/* Fails on kernels without CONFIG_ANON_VMA_NAME, but profilers also watch for the call itself. */
static int name_mapping(void *mapping) {
  return prctl(PR_SET_VMA, PR_SET_VMA_ANON_NAME, (unsigned long)mapping, sizeof(struct context_header), CONTEXT_NAME);
}

static int create_memfd(void) {
  int fd = (int)syscall(SYS_memfd_create, CONTEXT_NAME, MFD_CLOEXEC | MFD_ALLOW_SEALING | MFD_NOEXEC_SEAL);
  /* Kernels before 6.3 reject MFD_NOEXEC_SEAL. */
  if (fd < 0) fd = (int)syscall(SYS_memfd_create, CONTEXT_NAME, MFD_CLOEXEC | MFD_ALLOW_SEALING);
  if (fd >= 0 && ftruncate(fd, sizeof(struct context_header)) != 0) {
    close(fd);
    return -1;
  }
  return fd;
}

/* Maps a new header for the current payload. Returns 0 or an errno. Async-signal-safe. */
static int create_mapping(void) {
  uint64_t published_at = now_ns();
  if (published_at == 0) return EINVAL;

  int fd = create_memfd();
  int flags = fd >= 0 ? MAP_PRIVATE : MAP_PRIVATE | MAP_ANONYMOUS;
  struct context_header *mapping = mmap(NULL, sizeof *mapping, PROT_READ | PROT_WRITE, flags, fd, 0);
  int error = errno;
  if (fd >= 0) close(fd);
  if (mapping == MAP_FAILED) return error;

  if (madvise(mapping, sizeof *mapping, MADV_DONTFORK) != 0) {
    error = errno;
    munmap(mapping, sizeof *mapping);
    return error;
  }

  memcpy(mapping->signature, CONTEXT_NAME, sizeof mapping->signature);
  mapping->version = CONTEXT_VERSION;
  mapping->payload_size = payload_size;
  mapping->payload = (uint64_t)(uintptr_t)payload;
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
  __atomic_store_n(&mapping->published_at_ns, published_at, __ATOMIC_SEQ_CST);

  /* An anonymous mapping can only be found by its name. */
  if (name_mapping(mapping) != 0 && fd < 0) {
    error = errno;
    munmap(mapping, sizeof *mapping);
    return error;
  }

  header = mapping;
  return 0;
}

static void update_mapping(void) {
  uint64_t previous = header->published_at_ns;

  __atomic_store_n(&header->published_at_ns, 0, __ATOMIC_SEQ_CST);
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
  header->payload = (uint64_t)(uintptr_t)payload;
  header->payload_size = payload_size;
  __atomic_thread_fence(__ATOMIC_SEQ_CST);

  uint64_t published_at = now_ns();
  if (published_at <= previous) published_at = previous + 1;
  __atomic_store_n(&header->published_at_ns, published_at, __ATOMIC_SEQ_CST);
  name_mapping(header);
}

/* Publishes size bytes, replacing what this process published before. Returns 0 or an errno. */
static int publish(const void *bytes, uint32_t size) {
  void *copy = malloc(size);
  if (copy == NULL) return ENOMEM;
  memcpy(copy, bytes, size);

  pthread_mutex_lock(&lock);
  void *old_payload = payload;
  uint32_t old_size = payload_size;
  payload = copy;
  payload_size = size;

  int error = 0;
  if (header != NULL) {
    update_mapping();
  } else {
    error = create_mapping();
  }
  if (error != 0) {
    payload = old_payload;
    payload_size = old_size;
    old_payload = copy;
  }
  pthread_mutex_unlock(&lock);

  free(old_payload);
  return error;
}

static void before_fork(void) { pthread_mutex_lock(&lock); }
static void after_fork_in_parent(void) { pthread_mutex_unlock(&lock); }

/*
 * The child has a copy of the payload but not the mapping (MADV_DONTFORK), so
 * it needs its own. A fork handler also covers Process.daemon, which bypasses
 * Process._fork.
 */
static void after_fork_in_child(void) {
  int saved_errno = errno;
  header = NULL;
  if (payload != NULL) create_mapping();
  pthread_mutex_unlock(&lock);
  errno = saved_errno;
}

/* Included here because ruby.h redefines errno as a call into the interpreter, which the fork handler must avoid. */
#include <ruby.h>

/* Native.publish(payload) -> 0, or the errno of the step that failed. */
static VALUE native_publish(VALUE self, VALUE bytes) {
  (void)self;
  const char *start = rb_string_value_ptr(&bytes);
  unsigned long size = rb_num2ulong(rb_str_length(bytes));
  if (size == 0 || size > UINT32_MAX) return rb_int2inum(EINVAL);
  int error = publish(start, (uint32_t)size);
  RB_GC_GUARD(bytes);
  return rb_int2inum(error);
}

__attribute__((visibility("default"))) void Init_dash0_process_context(void) {
  VALUE dash0 = rb_define_module("Dash0");
  VALUE opentelemetry = rb_define_module_under(dash0, "OpenTelemetry");
  VALUE process_context = rb_define_module_under(opentelemetry, "ProcessContext");
  VALUE native = rb_define_module_under(process_context, "Native");
  if (pthread_atfork(before_fork, after_fork_in_parent, after_fork_in_child) != 0) {
    rb_raise(rb_eRuntimeError, "could not register the fork handler");
  }
  rb_define_singleton_method(native, "publish", native_publish, 1);
}
