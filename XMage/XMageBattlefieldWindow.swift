#if os(macOS)
import SwiftUI

struct XMageBattlefieldWindow: View {
    @State private var selectedTab: BattlefieldInspectorTab = .card
    @State private var selectedPermanentID = "rhystic"
    @State private var isInspectorVisible = true

    private let players = [
        BattlefieldPreviewFixture.opponent,
        BattlefieldPreviewFixture.localPlayer
    ]

    private var selectedPermanent: BattlefieldPreviewPermanent? {
        players
            .flatMap(\.permanents)
            .first(where: { $0.id == selectedPermanentID })
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            phaseTracker

            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 12) {
                    ScrollView {
                        VStack(spacing: 10) {
                            playerSummary(BattlefieldPreviewFixture.opponent)
                            battlefieldLane(BattlefieldPreviewFixture.opponent)
                            stackStrip
                            battlefieldLane(BattlefieldPreviewFixture.localPlayer)
                            playerSummary(BattlefieldPreviewFixture.localPlayer)
                            spectatorHandShelf
                        }
                        .padding(.bottom, 8)
                    }
                    .scrollIndicators(.visible)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if isInspectorVisible {
                        BattlefieldInspector(
                            selectedTab: $selectedTab,
                            selectedPermanent: selectedPermanent,
                            onClose: { isInspectorVisible = false }
                        )
                        .frame(width: min(320, max(260, geometry.size.width * 0.24)))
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
                    Text("VIEW PREVIEW")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.orange)
                }
                Text("Two Player Duel · Sample match · Read-only")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.58))
            }

            Spacer()

            Label("Turn 7", systemImage: "arrow.clockwise")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.white.opacity(0.07), in: Capsule())

            Label("Sample data", systemImage: "circle.grid.2x2")
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.green)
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

    private var phaseTracker: some View {
        HStack(spacing: 5) {
            Text("TURN 7")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.trailing, 6)

            ForEach(["Untap", "Upkeep", "Draw", "Main 1", "Combat", "Main 2", "End"], id: \.self) { phase in
                let isCurrent = phase == "Main 1"
                Text(phase)
                    .font(.caption2.weight(isCurrent ? .bold : .medium))
                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.55))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background {
                        Capsule()
                            .fill(isCurrent ? Color.green.opacity(0.75) : Color.white.opacity(0.055))
                    }
            }

            Spacer(minLength: 8)

            Label("Player One active", systemImage: "person.fill")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.65))
        }
        .padding(.horizontal, 5)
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
                Text(player.isLocalPlayer ? "YOUR BATTLEFIELD" : "OPPONENT BATTLEFIELD")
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
                Text("2 objects · top resolves first")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.4))
            }
            .frame(width: 145, alignment: .leading)

            ForEach(BattlefieldPreviewFixture.stack) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text("\(item.kind) · \(item.controller) → \(item.target)")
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
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 11))
    }

    private var spectatorHandShelf: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("HIDDEN HANDS")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.54))
                Text("Spectator view · card faces are private")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.38))
            }
            .frame(width: 190, alignment: .leading)

            handBacks(count: BattlefieldPreviewFixture.opponent.handCount)
            Spacer(minLength: 0)
            Text("AetherPilot · 5")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.48))
            Divider()
                .frame(height: 32)
                .overlay(.white.opacity(0.18))
            Text("Nate · 6")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.48))
            handBacks(count: BattlefieldPreviewFixture.localPlayer.handCount)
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
