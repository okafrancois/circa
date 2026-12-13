#ifndef ORBIT_BRIDGE_CLI_FRAME_H_
#define ORBIT_BRIDGE_CLI_FRAME_H_

#include "include/cef_frame.h"
#include "include/cef_parser.h"
#include "include/cef_process_message.h"
#include <chrono>
#include <string>

namespace orbit_bridge {
inline constexpr char kCLIFrameRequest[] = "CircaCLI.Frame";
inline constexpr char kCLIFrameReply[] = "CircaCLI.FrameReply";
inline constexpr size_t kCLIFrameLimit = 2 * 1024 * 1024;

// No routing by a page-supplied frame index or a URL prefix. Recheck in the
// renderer as well, since the frame may navigate while the request is in flight.
inline bool MatchesCLIFrame(CefRefPtr<CefFrame> frame, const std::string& origin,
                            const std::string& name) {
  if (!frame || !frame->IsValid() || frame->IsMain() ||
      (!name.empty() && frame->GetName().ToString() != name)) return false;
  CefURLParts parts;
  if (!CefParseURL(frame->GetURL(), parts)) return false;
  const auto scheme = CefString(&parts.scheme).ToString();
  const auto host = CefString(&parts.host).ToString();
  auto port = CefString(&parts.port).ToString();
  if ((scheme != "http" && scheme != "https") || host.empty()) return false;
  if (port.empty()) port = scheme == "https" ? "443" : "80";
  return origin == scheme + "://" + host + ":" + port;
}

inline double CLIFrameTime() {
  return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
}  // namespace orbit_bridge

#endif  // ORBIT_BRIDGE_CLI_FRAME_H_
