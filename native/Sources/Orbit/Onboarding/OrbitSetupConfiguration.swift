import BrowserCore
import SwiftUI

@MainActor
struct OrbitSetupConfiguration: View {
    @ObservedObject var model: OrbitSetupModel
    @ObservedObject var ai: OrbitAIService

    static let helpers: [(String, WritableKeyPath<BrowserAIHelperPreferences, Bool>)] = [
        (uiText("Ask in Find"), \.askInFind), (uiText("Writing help"), \.writingHelp),
        (uiText("Tidy titles and downloads"), \.tidyTitlesAndDownloads),
        (uiText("Tidy Today"), \.tidyToday), (uiText("Link preview summaries"), \.linkPreviewSummaries)
    ]

    private var helperCount: Int {
        Self.helpers.filter { model.choices.helpers[keyPath: $0.1] }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(uiText("Choose your AI")).font(.system(size: 28, weight: .semibold)).tracking(-0.75)
            HStack(spacing: 10) {
                ForEach(OrbitAIService.order) { id in
                    let selected = model.choices.provider == id
                    let reason = model.synthetic ? nil : BrowserSettingsAIText.reason(ai.statuses[id]?.state)
                    Button { model.choices.provider = selected ? nil : id } label: {
                        VStack(spacing: 4) {
                            if id == .codex, let mark = BrowserSettingsAIMark.image(id) {
                                Image(nsImage: mark).renderingMode(.template).resizable().scaledToFit().frame(width: 23, height: 23)
                            } else { BrowserSettingsAIProgramTile(provider: id) }
                            Text(BrowserSettingsAIText.name(id)).fontWeight(.medium)
                            if let reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity).frame(height: 86).setupTile(selected)
                    }.buttonStyle(.plain).disabled(reason != nil).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(model.choices.provider == .onDevice
                 ? uiText("The on-device model handles quick tasks only.")
                 : uiText("Requested page content may be sent to your AI provider."))
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                row(uiText("AI features"), detail: uiFormat("%ld of 5", helperCount), symbol: "slider.horizontal.3", sheet: .helpers)
                Divider()
                Toggle(uiText("Read the current tab when I ask"), isOn: $model.choices.readPage)
                    .disabled(model.choices.provider == nil).padding(11)
            }.setupTile()
            VStack(spacing: 0) {
                control(model.choices.tools)
                Divider()
                row(uiText("CLI options"), detail: uiText("Skills and MCP"), symbol: "puzzlepiece.extension", sheet: .tools)
            }.setupTile()
        }
        .toggleStyle(OrbitSetupSwitchStyle())
        .sheet(item: $model.sheet) { sheet in
            VStack(alignment: .leading, spacing: 14) {
                Text(sheet == .tools ? uiText("CLI options") : uiText("AI features")).font(.title2).fontWeight(.semibold)
                if sheet == .tools { tools }
                else {
                    ForEach(Self.helpers.indices, id: \.self) { i in
                        Toggle(Self.helpers[i].0, isOn: $model.draft.helpers[dynamicMember: Self.helpers[i].1])
                    }
                }
                HStack {
                    Button(uiText("Cancel")) { model.sheet = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(uiText("Done")) {
                        model.choices = model.draft
                        model.sheet = nil
                    }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 440).toggleStyle(OrbitSetupSwitchStyle())
        }
    }

    private func row(_ title: String, detail: String, symbol: String, sheet: OrbitSetupModel.Sheet) -> some View {
        Button {
            model.draft = model.choices
            model.sheet = sheet
        } label: {
            HStack {
                OrbitIcon.view(sfName: symbol, pointSize: 16)
                Text(title).fontWeight(.medium)
                Spacer()
                Text(detail).foregroundStyle(.secondary)
                OrbitIcon.view(sfName: "chevron.right", pointSize: 12)
            }.padding(11).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func control(_ tools: OrbitSetupModel.Tools, inSheet toolsInSheet: Bool = false) -> some View {
        Toggle(isOn: Binding(get: { tools.control }, set: model.setControl)) {
            HStack {
                OrbitIcon.view(sfName: "terminal", pointSize: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tools.install ? uiText("Allow command-line control") : uiText("Install and enable the CLI")).fontWeight(.medium)
                    Text(uiText("Control Circa from Terminal or your agents.")).font(.callout).foregroundStyle(.secondary)
                }
            }
        }.padding(11)
        .alert(uiText("Allow command-line control?"), isPresented: Binding(
            get: { model.confirming && (model.sheet == .tools) == toolsInSheet },
            set: { model.confirming = $0 }
        )) {
            Button(uiText("Cancel"), role: .cancel) {}
            Button(tools.install ? uiText("Enable") : uiText("Install and enable")) { model.authorize() }
        } message: {
            Text(uiText("Programs running under your Mac account can read and control signed-in tabs. Private windows are excluded. You can stop access at any time."))
        }
    }

    @ViewBuilder private var tools: some View {
        Toggle(uiText("Install the circa command"), isOn: Binding(
            get: { model.draft.tools.install },
            set: { value in
                if !value { model.draft.tools.stop() }
                model.draft.tools.install = value
                model.draft.tools.installWithControl = false
            }
        ))
        control(model.draft.tools, inSheet: true).setupTile()
        Text(uiText("Install agent skills")).fontWeight(.semibold)
        ForEach(["codex", "claude", "agents"], id: \.self) { key in
            Toggle(key == "codex" ? uiText("Codex") : key == "claude" ? uiText("Claude Code") : uiText("Shared skills folder"),
                   isOn: Binding(get: { model.draft.tools.skills.contains(key) }, set: { enabled in
                if enabled { model.draft.tools.skills.insert(key) } else { model.draft.tools.skills.remove(key) }
            }))
        }
        Text(uiText("Existing skill folders are kept.")).font(.callout).foregroundStyle(.secondary)
        Divider()
        Text(uiText("Connect with MCP")).fontWeight(.semibold)
        Text(uiText("After opening a tab, use circa tabs to find its ID. Start a read-only server for that tab in your MCP client."))
            .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: "circa mcp --tab <UUID>").font(.system(.body, design: .monospaced)).textSelection(.enabled)
    }
}

/// Retain the native switch label for VoiceOver while aligning the visible row to the leading edge.
struct OrbitSetupSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 8)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}
