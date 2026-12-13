import AppKit
import BrowserCore
import BrowserShell
import SwiftUI

@MainActor
struct OrbitSetupView: View {
    @ObservedObject var model: OrbitSetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var entered = false

    private var movement: Animation? {
        reduceMotion || OrbitMotionPreferences.prefersReducedMotion ? nil : .spring(response: 0.41, dampingFraction: 0.82)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Image(nsImage: OrbitSetupArt.landscape).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped().accessibilityHidden(true)
                HStack(spacing: 0) {
                    sidebar.frame(width: min(216, geo.size.width * 0.23))
                        .background(Color(nsColor: .windowBackgroundColor).opacity(0.68))
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        VStack(alignment: .leading, spacing: 0) {
                            switch model.page {
                            case .importing: importing
                            case .space: space
                            case .demo: demo
                            case .configure: OrbitSetupConfiguration(model: model, ai: model.ai)
                            }
                        }
                        .frame(maxWidth: 506, maxHeight: .infinity, alignment: .topLeading)
                        .id(model.page)
                        .transition(.asymmetric(insertion: .offset(x: 36).combined(with: .opacity), removal: .opacity))
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 28)
                        if let error = model.error {
                            Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 28).padding(.top, 6)
                        }
                        footer.padding(.horizontal, 28).padding(.vertical, 16)
                    }
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
                    .padding([.top, .bottom, .trailing], 4)
                }
                .frame(width: min(980, geo.size.width * 0.93), height: min(630, geo.size.height - 52))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
                .clipShape(RoundedRectangle(cornerRadius: 17))
                .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.2), radius: 24, y: 12)
                .animation(movement, value: model.page)
                .disabled(model.busy)
                .mask(RoundedRectangle(cornerRadius: 17).frame(maxWidth: entered ? .infinity : 434, maxHeight: entered ? .infinity : 354))
            }
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(movement) { entered = true } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ForEach(["sidebar.left", "chevron.left", "chevron.right", "arrow.clockwise"], id: \.self) {
                    OrbitIcon.view(sfName: $0, pointSize: 14)
                }
            }.foregroundStyle(.primary.opacity(0.72)).padding(.horizontal, 6).padding(.top, 4)
            Label(uiText("Search"), systemImage: "magnifyingglass").foregroundStyle(.primary.opacity(0.72))
                .frame(maxWidth: .infinity, alignment: .leading).padding(9).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            if !model.pins.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                    ForEach(model.pins, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.06)).aspectRatio(1, contentMode: .fit)
                            .overlay(siteIcon(i)).transition(.scale.combined(with: .opacity))
                    }
                }
            }
            HStack(spacing: 6) {
                if let image = OrbitInterfaceMark.template { Image(nsImage: image).resizable().frame(width: 14, height: 14) }
                Text(OrbitOnboardingFirstSpace.name).fontWeight(.semibold)
            }.padding(.horizontal, 6)
            if let source = model.source { Label(source.name, systemImage: "folder").padding(.horizontal, 6) }
            Divider()
            Label(uiText("New Tab"), systemImage: "plus").foregroundStyle(.primary.opacity(0.72)).padding(.horizontal, 6)
            Label(model.page == .demo ? uiText("Two days on the coast") : uiText("Welcome to Circa"), systemImage: "macwindow")
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
            Spacer()
        }.padding(12).font(.system(size: 12)).accessibilityHidden(true)
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { i in
                    let current = min(2, model.page.rawValue) == i
                    Capsule().fill(.primary.opacity(current ? 1 : 0.18)).frame(width: current ? 16 : 6, height: 6)
                }
            }
            HStack {
                Button(action: model.back) { Label(uiText("Back"), systemImage: "chevron.left") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
                Spacer()
            }
        }.padding(.horizontal, 20).frame(height: 52)
    }

    private func title(_ text: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(text).font(.system(size: 28, weight: .semibold)).tracking(-0.75)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 17)
    }

    @ViewBuilder private var importing: some View {
        title(uiText("Bring your tabs over"), uiText("Choose a browser to import from. You can also start fresh."))
        if let sources = model.sources {
            if sources.isEmpty { Text(uiText("No browser found. You can import later in Settings.")).foregroundStyle(.secondary) }
            else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 10) {
                        ForEach(sources, id: \.id) { source in
                            let chosen = model.source == source
                            Button { model.select(chosen ? nil : source) } label: {
                                VStack(spacing: 5) {
                                    if let icon = OrbitOnboardingArtwork.artwork(for: source, synthetic: model.synthetic).0 {
                                        Image(nsImage: icon).resizable().frame(width: 45, height: 45)
                                    }
                                    Text(source.name).fontWeight(.medium).lineLimit(1)
                                }.frame(maxWidth: .infinity).frame(height: 92).setupTile(chosen)
                            }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                    }.padding(2)
                }.frame(maxHeight: 208)
                if let source = model.source {
                    if source.offersProfilePicker {
                        Picker(uiText("Profile"), selection: $model.profile) {
                            ForEach(source.profiles, id: \.directory) { Text($0.name).tag(Optional($0.directory)) }
                        }.padding(.vertical, 8)
                    }
                    Text(uiText("Review the data in the import window after setup. Nothing will be copied until you confirm."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else { ProgressView().controlSize(.small) }
    }

    private func siteIcon(_ index: Int) -> some View {
        let site = model.sites[index]
        return Image(nsImage: OrbitSetupArt.icon(site)).resizable().scaledToFit().frame(width: 20, height: 20)
            .background(site.url.host == "github.com" && scheme == .dark ? Color.white : .clear, in: Circle())
            .accessibilityHidden(true)
    }

    private var space: some View {
        VStack(alignment: .leading, spacing: 0) {
            title(uiText("Your first Space"), uiText("Choose your favorites. They stay at the top of the sidebar."))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(model.sites.indices, id: \.self) { index in
                    let site = model.sites[index]
                    let checked = model.pins.contains(index)
                    Button { withAnimation(movement) { model.togglePin(index) } } label: {
                        HStack(spacing: 9) {
                            siteIcon(index)
                            Text(site.url.host == "calendar.google.com" ? uiText("Google Calendar") : site.title).fontWeight(.medium)
                            Spacer(minLength: 0)
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 16)).foregroundStyle(checked ? Color.accentColor : .secondary.opacity(0.4))
                        }.padding(.horizontal, 11).frame(height: 42).setupTile()
                    }.buttonStyle(.plain).accessibilityIdentifier("setup-pin-" + String(index)).accessibilityAddTraits(checked ? .isSelected : [])
                }
            }
            Toggle(isOn: $model.sync) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(uiText("Sync with iCloud")).fontWeight(.medium)
                    Text(syncText).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.toggleStyle(OrbitSetupSwitchStyle()).disabled(model.syncAvailability != .available).padding(12).setupTile().padding(.top, 14)
        }
    }

    private var syncText: String {
        switch model.syncAvailability {
        case .available: uiText("Keep Spaces, tabs and favorites in sync across your Macs.")
        case .signedOut: uiText("Sign in to iCloud in System Settings to sync.")
        case .unavailable: uiText("iCloud sync is unavailable on this Mac.")
        }
    }

    @ViewBuilder private var demo: some View {
        title(uiText("A little help from AI"), uiText("Try summarizing this example. Nothing is sent to a service."))
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: OrbitSetupArt.landscape).resizable().scaledToFill().frame(height: 100).clipped()
            VStack(alignment: .leading, spacing: 10) {
                Text(uiText("Two days on the coast")).font(.headline)
                if model.summarized {
                    Text(uiText("Sample summary")).fontWeight(.medium).foregroundStyle(Color.accentColor)
                    Text(uiText("Visit the lighthouse on Saturday and catch the 11 am ferry on Sunday."))
                } else {
                    Text(uiText("On Saturday, follow the coastal path from the harbor to the lighthouse. Walk back along the beach at low tide. On Sunday, visit the market before taking the 11 am ferry to the islands."))
                }
                Button { model.summarized.toggle() } label: {
                    Label(model.summarized ? uiText("Show original") : uiText("Summarize this page"), systemImage: "sparkles")
                }
            }.padding(15)
        }.setupTile().clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var footer: some View {
        HStack {
            switch model.page {
            case .importing:
                if model.source != nil {
                    secondary(uiText("Start fresh")) { model.select(nil); model.page = .space }
                    Spacer()
                    primary(uiText("Continue")) { model.page = .space }
                } else {
                    Spacer()
                    primary(uiText("Start fresh")) { model.page = .space }
                }
            case .space:
                secondary(uiText("Open Circa")) { model.finish() }
                Spacer()
                primary(uiText("Continue")) { model.page = .demo }
            case .demo:
                secondary(uiText("Later")) { model.finish() }
                Spacer()
                primary(uiText("Set up AI")) { model.configure() }
            case .configure:
                secondary(uiText("Later")) { model.finish() }
                Spacer()
                primary(model.choices.provider == nil && model.choices.tools.install && !model.choices.tools.control ? uiText("Open Circa") : uiText("Enable and open")) { model.finish(includeAI: true) }
                    .disabled(!model.choices.hasChanges)
            }
        }
    }

    private func primary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(.medium).padding(.horizontal, 16).frame(height: 36)
                .foregroundStyle(Color(nsColor: .windowBackgroundColor)).background(Color.primary, in: Capsule())
        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
    }

    private func secondary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).foregroundStyle(.secondary)
    }
}

extension View {
    func setupTile(_ selected: Bool = false) -> some View {
        background(selected ? Color.accentColor.opacity(0.07) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .primary.opacity(0.09), lineWidth: selected ? 2 : 1))
    }
}
