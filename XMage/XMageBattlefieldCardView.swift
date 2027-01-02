#if os(macOS)
import SwiftUI

struct BattlefieldPermanentCard: View {
    let permanent: BattlefieldPreviewPermanent
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(
                        LinearGradient(
                            colors: [permanent.accent.opacity(0.95), permanent.accent.opacity(0.52), Color.black.opacity(0.92)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 3) {
                        Text(permanent.name)
                            .font(.system(size: 9, weight: .bold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 1)
                        if !permanent.manaCost.isEmpty {
                            Text(permanent.manaCost)
                                .font(.system(size: 8, weight: .heavy, design: .rounded))
                                .padding(3)
                                .background(Color.black.opacity(0.32), in: Capsule())
                        }
                    }
                    .foregroundStyle(.white)

                    Spacer(minLength: 0)

                    Image(systemName: permanent.symbol)
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.78))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Text(permanent.typeLine)
                        .font(.system(size: 7, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)

                    HStack {
                        if let counters = permanent.counters {
                            Text(counters)
                                .font(.system(size: 7, weight: .semibold))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                        Spacer()
                        if let stats = permanent.powerToughness {
                            Text(stats)
                                .font(.system(size: 9, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.5), in: Capsule())
                        }
                    }
                }
                .padding(7)

                if permanent.isTapped {
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color.orange.opacity(0.9), lineWidth: 2)
                        .padding(2)
                    VStack {
                        HStack {
                            Spacer()
                            Text("TAPPED")
                                .font(.system(size: 7, weight: .heavy, design: .rounded))
                                .tracking(0.6)
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(Color.black.opacity(0.65), in: Capsule())
                        }
                        Spacer()
                    }
                    .padding(5)
                }
            }
            .frame(width: 112, height: 156)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(isSelected ? Color.green : Color.white.opacity(0.2), lineWidth: isSelected ? 2.5 : 1)
            }
            .shadow(color: isSelected ? Color.green.opacity(0.22) : .black.opacity(0.2), radius: isSelected ? 9 : 4, y: 3)
            .rotationEffect(.degrees(permanent.isTapped ? 90 : 0))
            .frame(width: permanent.isTapped ? 156 : 112, height: permanent.isTapped ? 112 : 156)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(permanent.name) · \(permanent.typeLine)")
    }
}

#endif
