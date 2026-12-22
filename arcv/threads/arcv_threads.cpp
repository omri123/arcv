//===- arcv_threads.cpp - Thread runtime for partitioned arcilator models -===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// PROTOTYPE (arcv threads spike). Minimal runtime for models compiled with
// `arcilator --threads=N`. The generated eval function calls
//
//   arcv_par_spawn(storage, fn, index)   for partitions 1..N-1
//   fn0(storage)                         partition 0, on the calling thread
//   arcv_par_join(storage)               wait for partitions 1..N-1
//
// once per clock edge. Worker `index` is a persistent thread that spins while
// waiting for work, so a dispatch costs one cache line transfer in each
// direction and no system call.
//
// Environment:
//   ARCV_THREAD_CPUS=c0,c1,...  pin the calling thread to c0 and worker i to
//                               ci (default: no pinning)
//   ARCV_THREAD_SPIN=n          pause iterations before a waiting thread
//                               starts yielding (default 20000)
//   ARCV_THREAD_PROF=1          print per-thread busy time and the time the
//                               calling thread spent waiting in joins at exit
//
// One model instance may be evaluated at a time per process (the pool is
// global and not reentrant). This restriction is prototype-only.
//
//===----------------------------------------------------------------------===//

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#ifdef __linux__
#include <pthread.h>
#include <sched.h>
#endif

#if defined(__x86_64__) || defined(__i386__)
#include <immintrin.h>
static inline void cpuRelax() { _mm_pause(); }
#elif defined(__aarch64__)
static inline void cpuRelax() { __asm__ __volatile__("yield"); }
#else
static inline void cpuRelax() {}
#endif

namespace {

using PartFn = void (*)(void *);

struct alignas(64) Worker {
  // 0 = idle, 1 = work posted, 2 = shut down.
  std::atomic<uint32_t> state{0};
  PartFn fn = nullptr;
  void *arg = nullptr;
  std::thread thread;
  uint64_t busyNs = 0;
  uint64_t calls = 0;
  char pad[64];
};

struct Pool {
  std::vector<std::unique_ptr<Worker>> workers; // index 0 unused
  std::vector<int> cpus;
  unsigned spin = 20000;
  bool mainPinned = false;
  bool prof = false;
  uint64_t joinNs = 0, joins = 0, localNs = 0, lastSpawn = 0;

  static uint64_t now() {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
  }

  Pool() {
    if (const char *env = getenv("ARCV_THREAD_SPIN"))
      spin = strtoul(env, nullptr, 10);
    if (const char *env = getenv("ARCV_THREAD_PROF"))
      prof = atoi(env) != 0;
    if (const char *env = getenv("ARCV_THREAD_CPUS")) {
      std::string s(env);
      size_t pos = 0;
      while (pos < s.size()) {
        size_t end = s.find(',', pos);
        if (end == std::string::npos)
          end = s.size();
        cpus.push_back(atoi(s.substr(pos, end - pos).c_str()));
        pos = end + 1;
      }
    }
  }

  ~Pool() {
    for (auto &w : workers) {
      if (!w)
        continue;
      waitIdle(*w);
      w->state.store(2, std::memory_order_release);
      w->thread.join();
    }
    if (prof) {
      fprintf(stderr,
              "[arcv-threads] joins %llu, waited %.3f s; calling thread "
              "between spawn and join %.3f s\n",
              (unsigned long long)joins, joinNs * 1e-9, localNs * 1e-9);
      for (size_t i = 0; i < workers.size(); ++i)
        if (workers[i])
          fprintf(stderr, "[arcv-threads] worker %zu: %llu calls, %.3f s\n",
                  i, (unsigned long long)workers[i]->calls,
                  workers[i]->busyNs * 1e-9);
    }
  }

  static void pin(int cpu) {
#ifdef __linux__
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(cpu, &set);
    pthread_setaffinity_np(pthread_self(), sizeof(set), &set);
#endif
  }

  void waitIdle(Worker &w) {
    unsigned n = 0;
    while (w.state.load(std::memory_order_acquire) == 1) {
      if (++n < spin)
        cpuRelax();
      else
        std::this_thread::yield();
    }
  }

  void run(Worker &w, unsigned index) {
    if (index < cpus.size())
      pin(cpus[index]);
    unsigned n = 0;
    for (;;) {
      uint32_t s = w.state.load(std::memory_order_acquire);
      if (s == 1) {
        if (prof) {
          uint64_t t0 = now();
          w.fn(w.arg);
          w.busyNs += now() - t0;
          ++w.calls;
        } else {
          w.fn(w.arg);
        }
        w.state.store(0, std::memory_order_release);
        n = 0;
        continue;
      }
      if (s == 2)
        return;
      if (++n < spin)
        cpuRelax();
      else
        std::this_thread::yield();
    }
  }

  Worker &get(unsigned index) {
    if (!mainPinned) {
      mainPinned = true;
      if (!cpus.empty())
        pin(cpus[0]);
    }
    if (index >= workers.size())
      workers.resize(index + 1);
    if (!workers[index]) {
      workers[index] = std::make_unique<Worker>();
      Worker *w = workers[index].get();
      w->thread = std::thread([this, w, index] { run(*w, index); });
    }
    return *workers[index];
  }
};

Pool &pool() {
  static Pool p;
  return p;
}

} // namespace

extern "C" void arcv_par_spawn(void *storage, PartFn fn, uint32_t index) {
  Worker &w = pool().get(index);
  w.fn = fn;
  w.arg = storage;
  w.state.store(1, std::memory_order_release);
  if (pool().prof)
    pool().lastSpawn = Pool::now();
}

extern "C" void arcv_par_join(void *) {
  Pool &p = pool();
  uint64_t t0 = p.prof ? Pool::now() : 0;
  if (p.prof)
    p.localNs += t0 - p.lastSpawn;
  for (auto &w : p.workers)
    if (w)
      p.waitIdle(*w);
  if (p.prof) {
    p.joinNs += Pool::now() - t0;
    ++p.joins;
  }
}

extern "C" void arcv_par_copy(void *storage, uint32_t dst, uint32_t src,
                              uint32_t size) {
  __builtin_memcpy(static_cast<char *>(storage) + dst,
                   static_cast<char *>(storage) + src, size);
}
