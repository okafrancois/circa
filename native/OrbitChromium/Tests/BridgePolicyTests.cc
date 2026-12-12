// Pure bridge policy tests (OrbitBridgePolicy.h): no CEF, AppKit, browser process or user data.
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "OrbitBridgeFiles.h"
#include "OrbitBridgePolicy.h"

#include <fstream>

namespace {

int failures = 0;

void Check(bool condition, const char* what) {
  if (!condition) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++failures;
  }
}

using Ledger = orbit_bridge::KeyReceiptLedger<std::shared_ptr<int>>;
using orbit_bridge::AnswerUnhandledKey;
using orbit_bridge::NetworkPolicy;
using orbit_bridge::QuitPolicy;
using orbit_bridge::UnhandledKeyAnswer;

void KeyReceiptsAreBoundedPerSurface() {
  Ledger ledger;
  auto first = std::make_shared<int>(0);
  ledger.Track(1, 10, first);
  for (uint64_t id = 2; id <= Ledger::kPerSurface + 1; ++id) ledger.Track(id, 10, std::make_shared<int>(0));
  Check(ledger.CountFor(10) == Ledger::kPerSurface, "a surface keeps at most kPerSurface receipts");
  // The evicted candidate's late answer has no receipt and must be consumed, not redistributed.
  const uint64_t late = ledger.Take(10, first);
  Check(late == 0, "the oldest receipt of the surface was evicted");
  Check(AnswerUnhandledKey(late, /*was_candidate=*/true) == UnhandledKeyAnswer::kConsumed,
        "an evicted candidate is consumed");
  Check(AnswerUnhandledKey(0, /*was_candidate=*/false) == UnhandledKeyAnswer::kDefault,
        "a key that was never a candidate keeps CEF's default handling");
}

void OneSurfaceCannotEvictAnother() {
  Ledger ledger;
  auto quiet = std::make_shared<int>(0);
  ledger.Track(1, 20, quiet);
  for (uint64_t id = 2; id < 2 + 4 * Ledger::kPerSurface; ++id) ledger.Track(id, 30, std::make_shared<int>(0));
  Check(ledger.CountFor(30) == Ledger::kPerSurface, "the busy surface is bounded");
  const uint64_t receipt = ledger.Take(20, quiet);
  Check(receipt == 1, "the quiet surface keeps its receipt");
  Check(AnswerUnhandledKey(receipt, true) == UnhandledKeyAnswer::kReceipt, "a valid receipt is returned");
  Check(ledger.Take(20, quiet) == 0, "a receipt is used once");
}

void ReceiptsMatchSurfaceAndEvent() {
  Ledger ledger;
  auto event = std::make_shared<int>(0);
  ledger.Track(7, 40, event);
  Check(ledger.Take(41, event) == 0, "another surface cannot take the receipt");
  Check(ledger.Take(40, std::make_shared<int>(0)) == 0, "another event cannot take the receipt");
  ledger.ForgetSurface(40);
  Check(ledger.Take(40, event) == 0, "a closed surface's receipts are gone");
  Check(ledger.size() == 0, "nothing left after the surface closed");
}

void TotalIsBounded() {
  Ledger ledger;
  uint64_t id = 1;
  for (uint64_t surface = 1; surface <= 2 * Ledger::kTotal / Ledger::kPerSurface; ++surface)
    for (size_t index = 0; index < Ledger::kPerSurface; ++index) ledger.Track(id++, surface, std::make_shared<int>(0));
  Check(ledger.size() == Ledger::kTotal, "the ledger keeps at most kTotal receipts");
}

void QuitIsBounded() {
  Check(QuitPolicy::AfterStall(1) == QuitPolicy::Action::kRetryClose, "the first stall retries the closes");
  Check(QuitPolicy::AfterStall(QuitPolicy::kForceAfterStalls) == QuitPolicy::Action::kForceQuit,
        "the loop is forced to end after kForceAfterStalls stalls");
  Check(QuitPolicy::AfterStall(QuitPolicy::kForceAfterStalls + 5) == QuitPolicy::Action::kForceQuit,
        "a later stall never waits again");
  const int forced_after_ms = QuitPolicy::kCheckIntervalMs * static_cast<int>(QuitPolicy::kForceAfterStalls);
  // Forced end + CefShutdown under Chromium's 10 s MacShutdownWatchdog stay below the hard exit.
  Check(forced_after_ms + 10000 < QuitPolicy::kHardExitSeconds * 1000, "the hard exit comes after a forced shutdown");
  Check(QuitPolicy::kHardExitSeconds <= 60, "the quit is bounded to one minute");
}

bool HasSwitch(NetworkPolicy policy, const std::string& name, const std::string& value = "") {
  const auto switches = orbit_bridge::BrowserSwitches(policy);
  return std::any_of(switches.begin(), switches.end(),
                     [&](const auto& item) { return item.name == name && item.value == value; });
}

bool DisablesFeature(NetworkPolicy policy, const std::string& feature) {
  const auto features = orbit_bridge::DisabledFeatures(policy);
  return std::find(features.begin(), features.end(), feature) != features.end();
}

void RenderersRunWithoutXSLT() {
  const auto renderer = orbit_bridge::ChildProcessSwitches("renderer");
  Check(renderer.size() == 1 && renderer[0].name == "xslt-enabled-policy" && renderer[0].value == "false",
        "every renderer starts with XSLT off");
  for (const char* type : {"gpu-process", "utility", "", "Renderer"})
    Check(orbit_bridge::ChildProcessSwitches(type).empty(), "other process types get no renderer switch");
}

void NetworkSwitchesPerPolicy() {
  for (const auto policy : {NetworkPolicy::kHermetic, NetworkPolicy::kProduct}) {
    Check(DisablesFeature(policy, "ImageCopiedToast"),
          "hosted image copy never opens a Chromium Views toast");
  }
  // Every automated run stays hermetic.
  Check(HasSwitch(NetworkPolicy::kHermetic, "disable-background-networking"), "hermetic: no background networking");
  Check(HasSwitch(NetworkPolicy::kHermetic, "disable-component-update"), "hermetic: no component updater");
  Check(DisablesFeature(NetworkPolicy::kHermetic, "NetworkTimeServiceQuerying"), "hermetic: no network time");
  // The signed daily build updates its security components and extensions.
  Check(!HasSwitch(NetworkPolicy::kProduct, "disable-component-update"), "product: component updater (CRLSet, Widevine)");
  Check(!HasSwitch(NetworkPolicy::kProduct, "disable-background-networking"), "product: extension updates");
  Check(!DisablesFeature(NetworkPolicy::kProduct, "NetworkTimeServiceQuerying"), "product: Chrome's network time");
  Check(!HasSwitch(NetworkPolicy::kProduct, "component-updater"), "product: default component update schedule");
  // A synthetic test bundle that opts into the product policy checks components quickly.
  const auto synthetic = orbit_bridge::BrowserSwitches(NetworkPolicy::kProduct, true);
  Check(std::any_of(synthetic.begin(), synthetic.end(), [](const auto& item) {
          return item.name == "component-updater" && item.value == "fast-update"; }),
        "synthetic product network: fast component updates");
  Check(std::none_of(synthetic.begin(), synthetic.end(), [](const auto& item) {
          return item.name == "disable-component-update"; }), "synthetic product network: component updater on");
  const auto hermetic = orbit_bridge::BrowserSwitches(NetworkPolicy::kHermetic, true);
  Check(std::none_of(hermetic.begin(), hermetic.end(), [](const auto& item) { return item.name == "component-updater"; }),
        "hermetic synthetic runs never schedule component updates");
  for (const auto policy : {NetworkPolicy::kHermetic, NetworkPolicy::kProduct}) {
    Check(HasSwitch(policy, "disable-sync"), "sync stays off in every mode");
    Check(HasSwitch(policy, "no-first-run") && HasSwitch(policy, "no-default-browser-check"), "no first-run prompt");
    Check(HasSwitch(policy, "disable-breakpad"), "no crash reporter");
    Check(!HasSwitch(policy, "password-store"), "platform encryption provider selects the store");
    Check(DisablesFeature(policy, "AutofillServerCommunication"), "no autofill crowdsourcing upload");
    Check(!HasSwitch(policy, "variations-server-url") && !HasSwitch(policy, "enable-crash-reporter"),
          "no variations server or crash upload");
    // CH-ESSENTIALS: Chrome's Views login prompt and print preview crash in hosted mode.
    Check(HasSwitch(policy, "disable-chrome-login-prompt"), "HTTP auth reaches GetAuthCredentials");
    Check(HasSwitch(policy, "disable-print-preview"), "print uses the system print panel");
  }
}

void EssentialSurfacePolicies() {
  using orbit_bridge::BeforeUnloadRoute;
  using orbit_bridge::RouteBeforeUnload;
  Check(RouteBeforeUnload(true, false, false) == BeforeUnloadRoute::kAsk,
        "a navigation, reload or confirmed close asks the user");
  Check(RouteBeforeUnload(true, false, true) == BeforeUnloadRoute::kProceed,
        "a close the shell decided (dispose) never asks");
  Check(RouteBeforeUnload(true, true, false) == BeforeUnloadRoute::kProceed, "quitting never asks");
  Check(RouteBeforeUnload(false, false, false) == BeforeUnloadRoute::kProceed, "an unknown host never asks");
  Check(orbit_bridge::AllowsFolderChooser(false, 0), "an Alloy folder chooser has no tab-modal confirmation");
  Check(!orbit_bridge::AllowsFolderChooser(true, 0), "a hosted folder chooser is refused without the patch");
  Check(orbit_bridge::AllowsFolderChooser(true, 1), "the essentials patch allows a hosted folder chooser");
  const auto& names = orbit_bridge::ContextMenuCommandNames();
  std::set<std::string> unique(names.begin(), names.end());
  Check(unique.size() == names.size(), "context menu command names are unique");
  Check(unique.contains("IDC_CONTENT_CONTEXT_INSPECTELEMENT") && unique.contains("IDC_SPELLCHECK_SUGGESTION_0"),
        "inspect and spelling suggestions are offered");
  Check(!unique.contains("IDC_VIEW_SOURCE") && !unique.contains("IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW") &&
            !unique.contains("IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD") &&
            !unique.contains("IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW"),
        "commands that would add tabs or windows Orbit does not place are never executed by Chrome");
  // Open Link in New Tab reaches OnOpenURLFromTab with the frame as initiator; the shell places it.
  Check(unique.contains("IDC_CONTENT_CONTEXT_OPENLINKNEWTAB"), "Open Link in New Tab runs Chrome's own command");
  const std::set<int32_t> offered = {50150, 50162};
  Check(orbit_bridge::AcceptsContextMenuCommand(50150, offered), "an offered command is executed");
  Check(!orbit_bridge::AcceptsContextMenuCommand(50151, offered), "a command not offered for this request cancels");
  Check(!orbit_bridge::AcceptsContextMenuCommand(-1, offered), "a negative id cancels");
}

void InitialProfileStaysPinned() {
  using orbit_bridge::IsPinnedInitialProfile;
  using orbit_bridge::OverridesInitialProfile;
  for (const char* argument : {"--ignore-profile-directory-if-not-exists", "--profile-directory=profile-x",
                               "--profile-directory", "--user-data-dir=/private/tmp/other"})
    Check(OverridesInitialProfile(argument), "a switch that moves or bypasses the pin refuses the run");
  for (const char* argument : {"--profile-directory-hint", "--orbit-data-root=/private/tmp/x", "--use-mock-keychain"})
    Check(!OverridesInitialProfile(argument), "unrelated arguments are accepted");
  const std::string root = "/private/tmp/orbit-run/data/Chromium";
  Check(IsPinnedInitialProfile(root, root + "/Default", true), "the pinned Default is accepted");
  Check(!IsPinnedInitialProfile(root, root + "/default", true), "another spelling (case-sensitive volume) fails closed");
  Check(!IsPinnedInitialProfile(root, root + "/profile-1234", true), "last_used's Orbit profile fails closed");
  Check(!IsPinnedInitialProfile(root, root + "/Default", false), "a Default that is another file fails closed");
  Check(!IsPinnedInitialProfile(root, "/private/tmp/elsewhere/Default", true), "a Default outside the root fails closed");
  Check(!IsPinnedInitialProfile("", "/Default", true), "an unresolved root fails closed");
}

void FeatureListsMerge() {
  Check(orbit_bridge::MergeFeatureLists({"MacAppCodeSignClone", "", "A,B", "B,NetworkTimeServiceQuerying"})
            == "MacAppCodeSignClone,A,B,NetworkTimeServiceQuerying",
        "argument, extra and policy features become one value without duplicates");
  Check(orbit_bridge::MergeFeatureLists({",,", ""}).empty(), "empty lists stay empty");
}

// --- CHROMIUM-APP-R3: allow-listed browser arguments (review HIGH 1, MEDIUM 7) ---

std::string TemporaryDirectory(const char* name) {
  std::string pattern = "/private/tmp/orbit-bridge-" + std::string(name) + "-XXXXXX";
  char* created = mkdtemp(pattern.data());
  char resolved[PATH_MAX];
  return created && realpath(created, resolved) ? std::string(resolved) : std::string();
}

void WriteFile(const std::string& path, const std::string& content) { std::ofstream(path) << content; }

bool Exists(const std::string& path) {
  struct stat info {};
  return lstat(path.c_str(), &info) == 0;
}

bool ExtensionOk(const std::string& path) {
  char resolved[PATH_MAX];
  struct stat manifest {};
  return !path.empty() && path[0] == '/' && realpath(path.c_str(), resolved) && path == resolved
         && lstat((path + "/manifest.json").c_str(), &manifest) == 0 && S_ISREG(manifest.st_mode);
}

void EngineCredentialsLeaveTheEnvironment() {
  setenv("GOOGLE_API_KEY", "synthetic-key", 1);
  setenv("GOOGLE_DEFAULT_CLIENT_ID", "synthetic-id", 1);
  setenv("GOOGLE_DEFAULT_CLIENT_SECRET", "synthetic-secret", 1);
  setenv("ORBIT_BRIDGE_POLICY_UNRELATED", "kept", 1);
  orbit_bridge::RemoveEngineCredentialsFromEnvironment();
  Check(!getenv("GOOGLE_API_KEY"), "the Safe Browsing key leaves the environment after initialization");
  Check(!getenv("GOOGLE_DEFAULT_CLIENT_ID") && !getenv("GOOGLE_DEFAULT_CLIENT_SECRET"),
        "OAuth client values leave the environment after initialization");
  const char* unrelated = getenv("ORBIT_BRIDGE_POLICY_UNRELATED");
  Check(unrelated && std::string(unrelated) == "kept", "unrelated variables stay");
  unsetenv("ORBIT_BRIDGE_POLICY_UNRELATED");
}

void ArgumentsAreAllowListed() {
  const std::string base = TemporaryDirectory("arguments");
  Check(!base.empty(), "temporary directory");
  const std::string extension = base + "/extension";
  mkdir(extension.c_str(), 0700);
  WriteFile(extension + "/manifest.json", "{}");
  const std::string linked = base + "/linked-extension";
  symlink(extension.c_str(), linked.c_str());
  const std::vector<std::string> arguments = {
      "--disk-cache-dir=" + base + "/escaped", "-disk-cache-dir=" + base + "/escaped2", "--crash-dumps-dir=/private/tmp/x",
      "--variations-server-url=http://127.0.0.1:1/v", "-force-enable-metrics-reporting", "--remote-debugging-port=9222",
      "--proxy-server=http://127.0.0.1:1", "--use-fake-device-for-media-stream", "--disable-features=MacAppCodeSignClone,B;C,Feature_2",
      "--load-extension=" + extension, "--load-extension=" + linked, "--orbit-data-root=/private/tmp/y", "positional",
      "--", "--use-fake-device-for-media-stream"};
  const auto hermetic = orbit_bridge::FilterBrowserArguments(arguments, /*product=*/0, ExtensionOk);
  Check(!hermetic.refused, "no profile switch: not refused");
  const std::vector<std::string> expected_kept = {"--use-fake-device-for-media-stream", "--load-extension=" + extension};
  Check(hermetic.kept == expected_kept, "hermetic keeps only fake devices and a real synthetic extension");
  const std::vector<std::string> expected_features = {"MacAppCodeSignClone", "Feature_2"};
  Check(hermetic.disabled_features == expected_features, "valid disabled features only");
  Check(hermetic.dropped >= 11, "path-bearing, network-policy and unknown switches are dropped");
  const auto product = orbit_bridge::FilterBrowserArguments(arguments, /*product=*/1, ExtensionOk);
  Check(product.kept.empty() && product.disabled_features.empty() && !product.refused,
        "the product gives Chromium none of the process's switches");
  for (const char* argument : {"-ignore-profile-directory-if-not-exists", "--ignore-profile-directory-if-not-exists",
                               "--PROFILE-DIRECTORY=profile-x", "-user-data-dir=/private/tmp/other", "-profile-directory"}) {
    Check(orbit_bridge::FilterBrowserArguments({argument}, 1, ExtensionOk).refused, "profile pin bypass refuses (any dash form)");
    Check(orbit_bridge::FilterBrowserArguments({argument}, 0, ExtensionOk).refused, "also in hermetic runs");
    Check(orbit_bridge::OverridesInitialProfile(argument), "single-dash and case variants are recognized");
  }
}

void OwnedUserDataDirIsBridgeOnly() {
  const std::string name = orbit_bridge::kOwnedUserDataDirSwitch;
  for (const std::string& argument : {"--" + name + "=/private/tmp/copied-root", "-" + name + "=/private/tmp/x", "--" + name}) {
    for (int product : {0, 1}) {
      const auto filtered = orbit_bridge::FilterBrowserArguments({argument}, product, ExtensionOk);
      Check(filtered.kept.empty() && filtered.dropped == 1 && !filtered.refused,
            "the owned user data directory never comes from process or shell arguments");
    }
  }
}

void ComponentExtensionIsBridgeOnly() {
  const std::string name = orbit_bridge::kComponentExtensionSwitch;
  for (const std::string& argument : {"--" + name + "=/private/tmp/extension", "-" + name + "=/private/tmp/x", "--" + name}) {
    for (int product : {0, 1}) {
      const auto filtered = orbit_bridge::FilterBrowserArguments({argument}, product, ExtensionOk);
      Check(filtered.kept.empty() && filtered.dropped == 1 && !filtered.refused,
            "the built-in component extension never comes from process or shell arguments");
    }
  }
}

void ExtensionUpdateSmokeIsConfined() {
  for (const char* port : {"1024", "65535", "32145"}) {
    const std::string flag = "--orbit-test-extension-updates=" + std::string(port);
    Check(orbit_bridge::FilterBrowserArguments({flag}, 0, ExtensionOk).kept == std::vector<std::string>{flag},
          "only a loopback proxy port is admitted in synthetic mode");
    Check(orbit_bridge::FilterBrowserArguments({flag}, 1, ExtensionOk).kept.empty(),
          "product never admits the update smoke switch");
  }
  for (const char* port : {"", "0", "80", "65536", "01234", "1234;DIRECT", "127.0.0.1:1234", "-1234", "1234/path"}) {
    Check(orbit_bridge::FilterBrowserArguments({"--orbit-test-extension-updates=" + std::string(port)}, 0, ExtensionOk).kept.empty(),
          "update smoke rejects malformed or privileged ports");
  }
}

// --- CHROMIUM-APP-R3: descriptor-anchored root (review HIGH 2, MEDIUM 5, MEDIUM 6) ---

void AnchoredRootRemovesOnlyItsOwnChildren() {
  using orbit_bridge::AnchoredRoot;
  const std::string base = TemporaryDirectory("root");
  const std::string root = base + "/Chromium";
  mkdir(root.c_str(), 0700);
  const std::string outside = base + "/outside-file";
  WriteFile(outside, "keep");
  // A profile with nested content and a link to a file outside the root.
  mkdir((root + "/profile-a").c_str(), 0700);
  mkdir((root + "/profile-a/Local Storage").c_str(), 0700);
  WriteFile(root + "/profile-a/Local Storage/leveldb", "data");
  WriteFile(root + "/profile-a/Preferences", "{}");
  symlink(outside.c_str(), (root + "/profile-a/Cookies").c_str());
  // A file left where a refused profile directory was.
  WriteFile(root + "/profile-refused", "file");

  const std::string linked_root = base + "/linked-root";
  symlink(root.c_str(), linked_root.c_str());
  Check(!AnchoredRoot::Open(linked_root), "a root reached through a symbolic link is refused");
  Check(!AnchoredRoot::Open(root + "/profile-refused"), "a root that is not a directory is refused");
  const auto anchor = AnchoredRoot::Open(root);
  Check(anchor && anchor->StillAtPath(), "the real root is anchored");
  if (!anchor) return;
  Check(anchor->Inspect("profile-a") == AnchoredRoot::Entry::kDirectory, "directory child");
  Check(anchor->Inspect("profile-refused") == AnchoredRoot::Entry::kOther, "file child");
  Check(anchor->Inspect("../outside-file") == AnchoredRoot::Entry::kError, "never a path outside the root");
  Check(anchor->RemoveChild("..") == AnchoredRoot::Removal::kRefused, "invalid child names are refused");

  Check(anchor->RemoveChild("profile-a") == AnchoredRoot::Removal::kRemoved, "a profile directory is removed");
  Check(!Exists(root + "/profile-a"), "nothing left under its name");
  Check(Exists(outside), "a link inside the profile is removed, never followed");
  Check(anchor->RemoveChild("profile-a") == AnchoredRoot::Removal::kAbsent, "removed then absent: distinct statuses");
  Check(anchor->RemoveChild("profile-refused") == AnchoredRoot::Removal::kRemoved, "a file in place of a profile is cleaned up");
  Check(anchor->RemoveChild("profile-refused") == AnchoredRoot::Removal::kAbsent, "then absent");

  mkdir((root + "/profile-worker").c_str(), 0700);
  WriteFile(root + "/profile-worker/data", "worker");
  symlink(outside.c_str(), (root + "/profile-worker/link").c_str());
  std::unique_ptr<AnchoredRoot::RetiredChild> retired;
  Check(anchor->RetireChild("profile-worker", &retired) == AnchoredRoot::Removal::kRemoved && retired,
        "retirement returns a descriptor-owned cleanup job");
  Check(!Exists(root + "/profile-worker"), "retirement makes the original name unavailable immediately");
  Check(retired->Remove(), "worker removes the retired tree without bridge state");
  Check(Exists(outside), "worker never follows a retired symlink");
  mkdir((root + "/profile-failure").c_str(), 0000);
  Check(anchor->RetireChild("profile-failure", &retired) == AnchoredRoot::Removal::kRemoved,
        "unreadable tree can be atomically retired");
  Check(!retired->Remove(), "unreadable tree cleanup reports its failure");

  // Review HIGH 2 repro: after start-up, the root's name is replaced by a link to another
  // directory holding a same-named profile. Nothing is removed, here or there.
  const std::string elsewhere = base + "/elsewhere";
  mkdir(elsewhere.c_str(), 0700);
  mkdir((elsewhere + "/profile-b").c_str(), 0700);
  WriteFile(elsewhere + "/profile-b/marker", "foreign");
  mkdir((root + "/profile-b").c_str(), 0700);
  rename(root.c_str(), (base + "/Chromium.old").c_str());
  symlink(elsewhere.c_str(), root.c_str());
  Check(!anchor->StillAtPath(), "the replaced root is detected");
  Check(anchor->RemoveChild("profile-b") == AnchoredRoot::Removal::kRefused, "a replaced root refuses every removal");
  Check(Exists(elsewhere + "/profile-b/marker"), "the same-named profile elsewhere is untouched");
  Check(Exists(base + "/Chromium.old/profile-b"), "and so is the anchored directory's own");
}

}  // namespace

void OpenURLFromTabKeepsInitiatorWherePossible() {
  using orbit_bridge::OpenURLRoute;
  using orbit_bridge::RouteOpenURLFromTab;
  // Command-click (background) and Command-Shift-click (foreground) in a hosted tab: Chrome opens it.
  Check(RouteOpenURLFromTab(4, true, true, true, true) == OpenURLRoute::kEngineTab,
        "a background tab of a hosted source is created by the engine");
  Check(RouteOpenURLFromTab(3, true, true, false, false) == OpenURLRoute::kEngineTab,
        "a foreground tab keeps the engine path even from a subframe or without gesture");
  // Shift-click (new window) never leaves the logical Browser: reopened from the document.
  Check(RouteOpenURLFromTab(6, true, true, true, true) == OpenURLRoute::kReopen,
        "a new-window disposition from a main-frame gesture is reopened from the document");
  Check(RouteOpenURLFromTab(6, true, true, false, true) == OpenURLRoute::kReplay,
        "a subframe initiator is never replaced by the main document");
  Check(RouteOpenURLFromTab(6, true, true, true, false) == OpenURLRoute::kReplay,
        "a scripted open without gesture is not reopened");
  // Without hosting or without the framework's unowned-tab handler Chrome would make a window.
  Check(RouteOpenURLFromTab(4, false, true, true, true) == OpenURLRoute::kReopen,
        "a non-hosted source falls back to reopening");
  Check(RouteOpenURLFromTab(4, true, false, true, true) == OpenURLRoute::kReopen,
        "a framework without unowned tabs falls back to reopening");
  Check(RouteOpenURLFromTab(4, false, false, false, true) == OpenURLRoute::kReplay,
        "the replay remains the last resort");
  Check(static_cast<int32_t>(OpenURLRoute::kReplay) == 2,
        "kind 2 keeps its historical meaning for older shells");
  Check(orbit_bridge::MatchesEngineTabClaim(7, 9, 7, 9), "a claim matches its own window and profile");
  Check(!orbit_bridge::MatchesEngineTabClaim(7, 9, 8, 9), "another window's tab is not claimed");
  Check(!orbit_bridge::MatchesEngineTabClaim(7, 9, 7, 10), "another profile's tab is not claimed");
  Check(!orbit_bridge::MatchesEngineTabClaim(0, 0, 0, 0), "an empty claim matches nothing");
}

void DevToolsMethodsAreAllowListed() {
  using orbit_bridge::AllowsDevToolsMethod;
  for (bool laboratory : {false, true}) {
    for (const char* method : {"Runtime.evaluate", "Page.getFrameTree", "Page.createIsolatedWorld",
                               "Page.captureScreenshot", "DOM.getNodeForLocation", "Storage.clearDataForOrigin",
                               "Input.dispatchMouseEvent", "Input.dispatchKeyEvent", "Input.insertText"})
      Check(AllowsDevToolsMethod(method, laboratory), "a product method is allowed in every run");
    for (const char* method : {"", "Browser.close", "Browser.crash", "Target.createTarget", "Target.attachToTarget",
                               "Network.setCookies", "Fetch.enable", "Network.setRequestInterception",
                               "Page.navigate", "Debugger.enable", "Runtime.evaluate ", "runtime.evaluate",
                               "Runtime.evaluateX", "Storage.clearCookies", "Browser.grantPermissions"})
      Check(!AllowsDevToolsMethod(method, laboratory), "an unlisted method is refused in every run");
  }
  for (const char* method : {"Network.setCookie", "Emulation.setGeolocationOverride", "Security.setIgnoreCertificateErrors",
                             "Page.crash", "Target.getTargets", "WebAuthn.addVirtualAuthenticator", "Tracing.start"}) {
    Check(!AllowsDevToolsMethod(method, false), "a laboratory method is refused in a product run");
    Check(AllowsDevToolsMethod(method, true), "a laboratory method is allowed in a synthetic run");
  }
  std::set<std::string_view> product(std::begin(orbit_bridge::kDevToolsProductMethods),
                                     std::end(orbit_bridge::kDevToolsProductMethods));
  for (const auto method : orbit_bridge::kDevToolsLaboratoryMethods)
    Check(!product.contains(method), "a method is listed once");
}

int main() {
  DevToolsMethodsAreAllowListed();
  OpenURLFromTabKeepsInitiatorWherePossible();
  RenderersRunWithoutXSLT();
  KeyReceiptsAreBoundedPerSurface();
  OneSurfaceCannotEvictAnother();
  ReceiptsMatchSurfaceAndEvent();
  TotalIsBounded();
  QuitIsBounded();
  Check(!QuitPolicy::CanFinish(0, 0, 2),
        "cancelled browser creations must not let quit release initializing profiles");
  Check(!QuitPolicy::CanFinish(0, 0, 1),
        "one profile completion must not release another initializing profile");
  Check(QuitPolicy::CanFinish(0, 0, 0),
        "the final profile completion permits an otherwise drained shutdown");
  Check(!QuitPolicy::CanFinish(1, 0, 0) && !QuitPolicy::CanFinish(0, 1, 0),
        "profile readiness does not bypass browser close and creation barriers");
  NetworkSwitchesPerPolicy();
  FeatureListsMerge();
  InitialProfileStaysPinned();
  EssentialSurfacePolicies();
  ArgumentsAreAllowListed();
  EngineCredentialsLeaveTheEnvironment();
  ExtensionUpdateSmokeIsConfined();
  OwnedUserDataDirIsBridgeOnly();
  ComponentExtensionIsBridgeOnly();
  AnchoredRootRemovesOnlyItsOwnChildren();
  if (failures) return EXIT_FAILURE;
  std::printf("BridgePolicyTests: PASS\n");
  return EXIT_SUCCESS;
}
