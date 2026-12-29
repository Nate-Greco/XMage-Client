import Foundation

public struct ImageResolver: Sendable {
    private let providers: [any ImageProvider]

    public init(providers: [any ImageProvider]) {
        self.providers = providers
    }

    /// Returns candidates in preferred order: smallest rendition that satisfies the
    /// requested dimensions first; otherwise the largest available candidate.
    public func candidates(
        for request: ImageRequest,
        policy: ImageNetworkPolicy = .preset(for: .automatic)
    ) async throws -> [RemoteImageCandidate] {
        var all: [RemoteImageCandidate] = []
        for provider in providers {
            let supplied = try await provider.candidates(for: request)
            all.append(contentsOf: supplied.filter { $0.purpose == request.purpose })
        }

        guard !all.isEmpty else { throw CardImageError.emptyCandidates }
        let renditionLimited = all.filter { candidate in
            guard request.purpose == .fullCard else { return true }
            let rendition: ImageRendition
            switch candidate.rendition.lowercased() {
            case "small": rendition = .small
            case "normal": rendition = .normal
            case "large": rendition = .large
            case "png": rendition = .png
            default: return true
            }
            return rendition <= policy.maximumRendition
        }
        let eligible = renditionLimited.isEmpty ? all : renditionLimited
        let known = eligible.filter { $0.width != nil && $0.height != nil }
        let unknown = eligible.filter { $0.width == nil || $0.height == nil }
        let adequate = known.filter { $0.meets(request) }

        let sortedKnown: [RemoteImageCandidate]
        if adequate.isEmpty {
            sortedKnown = known.sorted { $0.pixelArea > $1.pixelArea }
        } else {
            sortedKnown = adequate.sorted { $0.pixelArea < $1.pixelArea }
        }
        return sortedKnown + unknown
    }
}
