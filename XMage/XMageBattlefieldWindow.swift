#if os(macOS)
import SwiftUI

struct XMageBattlefieldWindow: View {
    @ObservedObject var controller: XMageSessionController
    @ObservedObject private var connectionStatus: XMageSessionStatus
    @State private var selectedTab: BattlefieldInspectorTab = .card
    @State private var selectedPermanentID = "rhystic"
    @State private var isInspectorVisible = true

    init(controller: XMageSessionController) {
        self.controller = controller
        self.connectionStatus = controller.status
    }

    private var liveSnapshot: XMageGameSnapshot? {
        guard connectionStatus.isConnected else { return nil }
        return controller.clientState.gameSnapshot
    }

    private var expectsLiveGame: Bool {
        switch controller.clientState.phase {
        case .startingGame, .game, .gameOver, .replay:
            return true
        case .idle, .lobby, .draft:
            return false
        }
    }

    private var isShowingFixture: Bool {
        guard liveSnapshot == nil else { return false }
        switch controller.clientState.phase {
        case .idle, .lobby:
            return true
        case .draft, .startingGame, .game, .gameOver, .replay:
            return false
        }
    }

    private var players: [BattlefieldPreviewPlayer] {
        if let liveSnapshot {
            return liveSnapshot.battlefieldPreviewPlayers
        }
        return isShowingFixture
            ? [BattlefieldPreviewFixture.opponent, BattlefieldPreviewFixture.localPlayer]
            : []
    }

    private var stackItems: [BattlefieldPreviewStackItem] {
        if let liveSnapshot {
            return liveSnapshot.battlefieldPreviewStack
        }
        return isShowingFixture ? BattlefieldPreviewFixture.stack : []
    }

    private var logEntries: [BattlefieldPreviewLogEntry] {
        guard liveSnapshot != nil else {
            return isShowingFixture ? BattlefieldPreviewFixture.log : []
        }
        return controller.clientState.recentEvents.suffix(60).reversed().map { event in
            BattlefieldPreviewLogEntry(
                id: Int(event.messageID),
                time: "Event #\(event.messageID)",
                message: event.methodName,
                detail: event.eventKind,
                symbol: event.eventKind.hasPrefix("prompt.") ? "questionmark.circle" : "arrow.left.arrow.right"
            )
        }
    }

    private var chatEntries: [BattlefieldPreviewChatEntry] {
        guard liveSnapshot != nil else {
            return isShowingFixture
                ? BattlefieldPreviewFixture.chat.enumerated().map {
                    BattlefieldPreviewChatEntry(id: $0.offset, username: $0.element.0, message: $0.element.1)
                }
                : []
        }
        return controller.clientState.recentChats.suffix(60).enumerated().map { index, message in
            BattlefieldPreviewChatEntry(
                id: index,
                username: message.username ?? "Server",
                message: message.message ?? ""
            )
        }
    }

    private var selectedPermanent: BattlefieldPreviewPermanent? {
        players
            .flatMap(\.permanents)
            .first(where: { $0.id == selectedPermanentID })
    }

    var body: some View {
        VStack(spacing: 12) {
            header

            if let liveSnapshot {
                phaseTracker(for: liveSnapshot)
            } else if isShowingFixture {
                samplePhaseTracker
            } else {
                waitingPhase
            }

            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 12) {
                    ScrollView {
                        if !isShowingFixture && liveSnapshot == nil {
                            waitingForSnapshot
                                .frame(maxWidth: .infinity, minHeight: 420)
                        } else {
                            VStack(spacing: 10) {
                                ForEach(Array(players.enumerated()), id: \.element.id) { _, player in
                                    playerSummary(player)
                                    battlefieldLane(player)
                                }
                                stackStrip
                                spectatorHandShelf
                            }
                            .padding(.bottom, 8)
                        }
                    }
                    .scrollIndicators(.visible)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if isInspectorVisible {
                        BattlefieldInspector(
                            selectedTab: $selectedTab,
                            selectedPermanent: selectedPermanent,
                            stackItems: stackItems,
                            logEntries: logEntries,
                            chatEntries: chatEntries,
                            isLiveData: liveSnapshot != nil,
                            onClose: { isInspectorVisible = false }
                        )
                        .frame(width: min(340, max(260, geometry.size.width * 0.25)))
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: isInspectorVisible)
            }
        }
        .padding(16)
        .frame(minWidth: 1120, minHeight: 760)
        .background(Color(red: 0.075, green: 0.095, blue: 0.095))
        .preferredColorScheme(.dark)
        .onChange(of: controller.clientState.gameSnapshot) { _, snapshot in
            guard let firstID = snapshot?.battlefieldPreviewPlayers
                .flatMap(\.permanents)
                .first?.id else { return }
            selectedPermanentID = firstID
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color.green.opacity(0.16))
                Image(systemName: "rectangle.on.rectangle")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.green.opacity(0.95))
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Battlefield")
                        .font(.title2.weight(.bold))
                    Text(battlefieldStatusTitle)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(battlefieldStatusColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(battlefieldStatusColor)
                }
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.58))
            }

            Spacer()

            if let liveSnapshot {
                Label("Turn \(liveSnapshot.turn ?? 0)", systemImage: "arrow.clockwise")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.07), in: Capsule())
            } else if isShowingFixture {
                Label("Turn 7", systemImage: "arrow.clockwise")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.07), in: Capsule())
            }

            Label(liveSnapshot == nil ? (isShowingFixture ? "Sample data" : "Waiting for data") : "Live data", systemImage: "circle.grid.2x2")
                .font(.caption.weight(.medium))
                .foregroundStyle(liveSnapshot == nil && isShowingFixture ? Color.green : Color.cyan)
                .labelStyle(.titleAndIcon)

            Button {
                isInspectorVisible.toggle()
            } label: {
                Image(systemName: isInspectorVisible ? "sidebar.right" : "sidebar.left")
                    .font(.body.weight(.medium))
                    .frame(width: 34, height: 32)
            }
            .buttonStyle(.bordered)
            .tint(.white.opacity(0.7))
            .help(isInspectorVisible ? "Hide inspector" : "Show inspector")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    }

    private var battlefieldStatusTitle: String {
        if liveSnapshot != nil { return "LIVE SPECTATOR" }
        switch controller.clientState.phase {
        case .gameOver:
            return "GAME ENDED"
        case .draft:
            return "DRAFT"
        default:
            if expectsLiveGame && !connectionStatus.isConnected { return "DISCONNECTED" }
            return isShowingFixture ? "SAMPLE PREVIEW" : (expectsLiveGame ? "CONNECTING" : "NO LIVE GAME")
        }
    }

    private var battlefieldStatusColor: Color {
        if liveSnapshot != nil { return .green }
        if expectsLiveGame && !connectionStatus.isConnected { return .red }
        return .orange
    }

    private var headerSubtitle: String {
        if liveSnapshot != nil {
            return "Live XMage game · Read-only spectator"
        }
        switch controller.clientState.phase {
        case .gameOver:
            return "Watched game ended"
        case .draft:
            return "Draft in progress · No battlefield yet"
        default:
            if expectsLiveGame && !connectionStatus.isConnected {
                return connectionStatus.lastError ?? "XMage disconnected · Reconnect to resume watching"
            }
            if expectsLiveGame {
                return "Watching an XMage table · Waiting for game state"
            }
            return "Sample match · Read-only preview"
        }
    }

    private func phaseTracker(for snapshot: XMageGameSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("TURN \(snapshot.turn ?? 0)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))

            if let phase = snapshot.phase, !phase.isEmpty {
                phaseBadge(Self.displayPhase(phase), highlighted: true)
            }
            if let step = snapshot.step, !step.isEmpty {
                phaseBadge(Self.displayPhase(step), highlighted: true)
            }

            Spacer(minLength: 8)

            if let active = snapshot.activePlayerName, !active.isEmpty {
                Label("\(active) active", systemImage: "person.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
            }
            if let priority = snapshot.priorityPlayerName, !priority.isEmpty {
                Label("\(priority) priority", systemImage: "bolt.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.yellow.opacity(0.8))
            }
        }
        .padding(.horizontal, 5)
    }

    private var samplePhaseTracker: some View {
        HStack(spacing: 5) {
            Text("TURN 7")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.trailing, 6)

            ForEach(["Untap", "Upkeep", "Draw", "Main 1", "Combat", "Main 2", "End"], id: \.self) { phase in
                phaseBadge(phase, highlighted: phase == "Main 1")
            }

            Spacer(minLength: 8)

            Label("Player One active", systemImage: "person.fill")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.65))
        }
        .padding(.horizontal, 5)
    }

    private var waitingPhase: some View {
        HStack {
            Label("GAME STATE", systemImage: "eye")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
            Spacer()
            Text(controller.clientState.phase.title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.65))
        }
        .padding(.horizontal, 5)
    }

    private func phaseBadge(_ title: String, highlighted: Bool) -> some View {
        Text(title)
            .font(.caption2.weight(highlighted ? .bold : .medium))
            .foregroundStyle(highlighted ? Color.white : Color.white.opacity(0.55))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background {
                Capsule()
                    .fill(highlighted ? Color.green.opacity(0.75) : Color.white.opacity(0.055))
            }
    }

    private static func displayPhase(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "_", with: " ").capitalized
    }

    private var waitingTitle: String {
        switch controller.clientState.phase {
        case .draft:
            return "Draft in progress"
        case .gameOver:
            return "The watched game has ended"
        default:
            return expectsLiveGame && !connectionStatus.isConnected
                ? "XMage connection lost"
                : "Waiting for the first game snapshot"
        }
    }

    private var waitingDescription: String {
        switch controller.clientState.phase {
        case .draft:
            return "A battlefield will appear when a game starts."
        case .gameOver:
            return "The live battlefield is no longer active. Return to the lobby to watch another game."
        default:
            if expectsLiveGame && !connectionStatus.isConnected {
                return connectionStatus.lastError ?? "Reconnect to resume watching this table."
            }
            return "The watch request has been sent. This view will populate when XMage sends the game state."
        }
    }

    private var waitingForSnapshot: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text(waitingTitle)
                .font(.headline)
            Text(waitingDescription)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Text("No sample cards are shown while a live watch is pending.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func playerSummary(_ player: BattlefieldPreviewPlayer) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(player.isLocalPlayer ? Color.blue.opacity(0.24) : Color.purple.opacity(0.24))
                Image(systemName: player.isLocalPlayer ? "person.fill" : "person.crop.circle.fill")
                    .font(.title3)
                    .foregroundStyle(player.isLocalPlayer ? Color.cyan : Color.purple.opacity(0.95))
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(player.name)
                        .font(.subheadline.weight(.bold))
                    if player.isActive {
                        Text("ACTIVE")
                            .font(.system(size: 8, weight: .heavy, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(Color.green)
                    }
                    if player.hasPriority {
                        Text("PRIORITY")
                            .font(.system(size: 8, weight: .heavy, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(Color.yellow)
                    }
                }
                Text(player.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.48))
            }

            Spacer(minLength: 4)

            zoneBadge("hand.raised.fill", title: "Hand", count: player.handCount)
            zoneBadge("books.vertical.fill", title: "Library", count: player.libraryCount)
            zoneBadge("grave.fill", title: "Graveyard", count: player.graveyardCount)
            zoneBadge("sparkles", title: "Exile", count: player.exileCount)
            if player.commandCount > 0 {
                zoneBadge("crown.fill", title: "Command", count: player.commandCount)
            }

            VStack(alignment: .trailing, spacing: 1) {
                Text("\(player.life)")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(player.life <= 5 ? Color.red : Color.white)
                Text("LIFE")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(.white.opacity(0.42))
            }
            .frame(minWidth: 56, alignment: .trailing)

            if !player.mana.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(player.mana.enumerated()), id: \.offset) { _, mana in
                        Text("\(mana.count)\(mana.symbol)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(mana.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(mana.color.opacity(0.13), in: Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(player.isActive ? Color.green.opacity(0.09) : Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(player.isActive ? Color.green.opacity(0.26) : Color.white.opacity(0.075), lineWidth: 1)
        }
    }

    private func zoneBadge(_ symbol: String, title: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(.white.opacity(0.62))
        .help("\(title): \(count)")
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.05), in: Capsule())
    }

    private func battlefieldLane(_ player: BattlefieldPreviewPlayer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BATTLEFIELD · \(player.name.uppercased())")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.48))
                Spacer()
                Text("\(player.permanents.count) permanents")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.38))
            }

            ScrollView(.horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    ForEach(player.permanents) { permanent in
                        BattlefieldPermanentCard(
                            permanent: permanent,
                            isSelected: selectedPermanentID == permanent.id
                        ) {
                            selectedPermanentID = permanent.id
                            selectedTab = .card
                            isInspectorVisible = true
                        }
                    }
                    if player.permanents.isEmpty {
                        Text("No permanents")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.4))
                            .frame(maxWidth: .infinity, minHeight: 156)
                    }
                }
                .padding(.vertical, 7)
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.visible)
        }
        .padding(12)
        .background(Color(red: 0.12, green: 0.18, blue: 0.16).opacity(0.94), in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        }
    }

    private var stackStrip: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label("STACK", systemImage: "square.stack.3d.up")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.55))
                Text("\(stackItems.count) objects")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.4))
            }
            .frame(width: 145, alignment: .leading)

            if stackItems.isEmpty {
                Text("The stack is empty")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.38))
            } else {
                ForEach(stackItems) { item in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Text(item.kind)
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.5))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(item.manaCost)
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: 250, alignment: .leading)
                    .background(Color.blue.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Color.blue.opacity(0.22), lineWidth: 1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 11))
    }

    private var spectatorHandShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("HIDDEN HANDS")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.54))
                Text("Spectator view · card faces are private")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.38))
            }
            ScrollView(.horizontal) {
                HStack(spacing: 28) {
                    ForEach(Array(players.enumerated()), id: \.element.id) { _, player in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(player.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.72))
                                Text("\(player.handCount) cards")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                            handBacks(count: player.handCount)
                        }
                    }
                }
            }
            .scrollIndicators(.visible)
        }
        .padding(12)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }

    private func handBacks(count: Int) -> some View {
        HStack(spacing: -17) {
            ForEach(0..<min(count, 7), id: \.self) { index in
                RoundedRectangle(cornerRadius: 5)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.19, green: 0.24, blue: 0.34), Color(red: 0.11, green: 0.15, blue: 0.23)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.white.opacity(0.35), lineWidth: 1)
                            .padding(4)
                            .overlay {
                                Image(systemName: "sparkle")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.64))
                            }
                    }
                    .frame(width: 32, height: 45)
                    .rotationEffect(.degrees(Double(index - count / 2) * 1.8))
                    .zIndex(Double(index))
            }
        }
    }
}
#endif
