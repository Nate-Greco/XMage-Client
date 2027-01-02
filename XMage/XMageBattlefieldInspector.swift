#if os(macOS)
import SwiftUI

struct BattlefieldInspector: View {
    @Binding var selectedTab: BattlefieldInspectorTab
    let selectedPermanent: BattlefieldPreviewPermanent?
    let stackItems: [BattlefieldPreviewStackItem]
    let logEntries: [BattlefieldPreviewLogEntry]
    let chatEntries: [BattlefieldPreviewChatEntry]
    let isLiveData: Bool
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("INSPECTOR")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.48))
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Close inspector")
            }
            .padding(12)

            HStack(spacing: 3) {
                ForEach(BattlefieldInspectorTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 13, weight: .medium))
                            Text(tab.rawValue)
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(selectedTab == tab ? Color.white : Color.white.opacity(0.48))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(selectedTab == tab ? Color.green.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)

            Divider()
                .overlay(.white.opacity(0.1))
                .padding(.vertical, 8)

            Group {
                switch selectedTab {
                case .card:
                    cardInspector
                case .stack:
                    stackInspector
                case .log:
                    logInspector
                case .chat:
                    chatInspector
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private var cardInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let permanent = selectedPermanent {
                    BattlefieldPermanentCard(permanent: permanent, isSelected: false) {}
                        .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(permanent.name)
                            .font(.headline)
                        Text(permanent.manaCost.isEmpty ? "No mana cost" : permanent.manaCost)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                        Text(permanent.typeLine)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                        Divider().overlay(.white.opacity(0.12))
                        Text(permanent.rulesText)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                        if let stats = permanent.powerToughness {
                            HStack {
                                Text("Power / Toughness")
                                    .foregroundStyle(.white.opacity(0.5))
                                Spacer()
                                Text(stats)
                                    .fontWeight(.bold)
                            }
                            .font(.caption)
                        }
                        if let counters = permanent.counters {
                            Label(counters, systemImage: "circle.grid.2x2.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.horizontal, 12)
                } else {
                    ContentUnavailableView("Select a permanent", systemImage: "rectangle.portrait")
                }
            }
            .padding(.bottom, 12)
        }
    }

    private var stackInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("STACK OBJECTS")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.45))
                if stackItems.isEmpty {
                    ContentUnavailableView("Stack is empty", systemImage: "square.stack.3d.up")
                } else {
                    ForEach(Array(stackItems.enumerated()), id: \.element.id) { index, item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(index == 0 ? "FIRST REPORTED" : "STACK OBJECT")
                                    .font(.system(size: 8, weight: .heavy, design: .rounded))
                                    .tracking(0.8)
                                    .foregroundStyle(index == 0 ? Color.orange : Color.white.opacity(0.4))
                                Spacer()
                                Text(item.manaCost)
                                    .font(.caption.weight(.bold))
                            }
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                            Text(item.kind)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }
            .padding(12)
        }
    }

    private var logInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if logEntries.isEmpty {
                    ContentUnavailableView("No game events yet", systemImage: "clock.arrow.circlepath")
                } else {
                    ForEach(logEntries) { entry in
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: entry.symbol)
                                .font(.caption)
                                .foregroundStyle(.green)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.message)
                                    .font(.caption.weight(.semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(entry.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.48))
                                Text(entry.time)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.32))
                            }
                        }
                        Divider().overlay(.white.opacity(0.08))
                    }
                }
            }
            .padding(12)
        }
    }

    private var chatInspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if chatEntries.isEmpty {
                        ContentUnavailableView("No chat messages yet", systemImage: "bubble.left.and.bubble.right")
                    } else {
                        ForEach(chatEntries) { message in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(message.username)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.green)
                                Text(message.message)
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.78))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(12)
            }

            Text(isLiveData ? "Spectator chat is read-only." : "Chat is view-only in this preview.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.4))
                .padding(12)
        }
    }
}
#endif
