#include <execinfo.h>
#include <signal.h>
#include <unistd.h>

namespace {
void RecordFatalSignal(int number) {
  struct sigaction reset = {};
  reset.sa_handler = SIG_DFL;
  sigemptyset(&reset.sa_mask);
  sigaction(number, &reset, nullptr);
  static constexpr char marker[] = "orbit-smoke: fatal signal stack\n";
  write(STDERR_FILENO, marker, sizeof(marker) - 1);
  void* frames[64];
  const int count = backtrace(frames, 64);
  backtrace_symbols_fd(frames, count, STDERR_FILENO);
  // Preserve the fatal outcome after recording the stack.
  raise(number);
}
}  // namespace

extern "C" void OrbitSmokeInstallCrashDiagnostics() {
  // Warm up the unwinder before any signal. This is linked into the confined
  // smoke executable only; a production browser never installs these handlers.
  void* frame;
  backtrace(&frame, 1);
  struct sigaction action = {};
  action.sa_handler = RecordFatalSignal;
  action.sa_flags = SA_RESETHAND;
  sigemptyset(&action.sa_mask);
  const int signals[] = {SIGTRAP, SIGABRT, SIGILL};
  for (const int number : signals) {
    sigaction(number, &action, nullptr);
  }
}
