import Foundation

struct CustomEnvironmentTraversalLimits: Equatable, Sendable {
    static let production = CustomEnvironmentTraversalLimits(
        maximumEntityCount: 4_096,
        maximumDepth: 64,
        maximumCandidateEvaluations: 256
    )

    let maximumEntityCount: Int
    let maximumDepth: Int
    let maximumCandidateEvaluations: Int

    init(
        maximumEntityCount: Int,
        maximumDepth: Int,
        maximumCandidateEvaluations: Int
    ) {
        self.maximumEntityCount = max(1, maximumEntityCount)
        self.maximumDepth = max(0, maximumDepth)
        self.maximumCandidateEvaluations = max(0, maximumCandidateEvaluations)
    }
}

enum CustomEnvironmentScreenFallbackPolicy {
    enum Decision: Equatable {
        case useDiscoveredScreen
        case useFallbackScreenWithoutError
    }

    static let missingScreenLogSuffix = "using fallback video screen"
    static let subtitleBottomGap: Float = 0.15
    private static let screenNameKeywords: Set<String> = ["screen", "display", "tv", "monitor", "cinema", "video"]

    static func decision(hasDiscoveredScreen: Bool) -> Decision {
        hasDiscoveredScreen ? .useDiscoveredScreen : .useFallbackScreenWithoutError
    }

    static func showsEnvironmentIssue(for decision: Decision) -> Bool {
        switch decision {
        case .useDiscoveredScreen, .useFallbackScreenWithoutError:
            return false
        }
    }

    static func subtitleY(worldBoundsMinY: Float) -> Float {
        worldBoundsMinY - subtitleBottomGap
    }

    static func fallbackScreenBottomY(centerY: Float, height: Float) -> Float {
        centerY - (height / 2)
    }

    static func isLikelyScreenEntityName(_ name: String) -> Bool {
        normalizedEntityNameTokens(from: name).contains { token in
            screenNameKeywords.contains(token)
        }
    }

    /// Scores an unnamed mesh nested below a screen-named USDZ transform.
    /// Exporters commonly put `MovieScreen` on a group while leaving its actual
    /// display plane and decorative frame with generic child names. Accept only
    /// thin, landscape rectangles so a sphere, wall, or frame cannot win merely
    /// because it appears first in the hierarchy.
    static func inheritedScreenCandidateScore(extents: SIMD3<Float>) -> Float? {
        let dimensions = SIMD3<Float>(abs(extents.x), abs(extents.y), abs(extents.z))
        guard dimensions.x.isFinite,
              dimensions.y.isFinite,
              dimensions.z.isFinite,
              dimensions.x > 0,
              dimensions.y > 0,
              dimensions.z > 0 else {
            return nil
        }

        // Keep RealityKit's vertical Y axis instead of sorting all dimensions;
        // sorting would incorrectly reinterpret a portrait panel as landscape.
        // X/Z may swap when a screen faces sideways, so choose the larger as
        // horizontal width and require the other to remain thin.
        let height = dimensions.y
        let width = max(dimensions.x, dimensions.z)
        let thickness = min(dimensions.x, dimensions.z)
        guard thickness <= height * 0.20 else { return nil }

        let aspectRatio = width / height
        guard (1.15...3.5).contains(aspectRatio) else { return nil }

        let sixteenByNine: Float = 16.0 / 9.0
        let aspectQuality = max(0, 12 - abs(aspectRatio - sixteenByNine) * 6)
        let surfaceArea = min(width * height, 1_000)
        return 100 + aspectQuality + surfaceArea
    }

    private static func normalizedEntityNameTokens(from name: String) -> [String] {
        let characters = Array(name)
        var normalized = ""

        for index in characters.indices {
            let character = characters[index]
            guard character.isLetter || character.isNumber else {
                appendSeparatorIfNeeded(to: &normalized)
                continue
            }

            if shouldSeparateBeforeCharacter(at: index, in: characters) {
                appendSeparatorIfNeeded(to: &normalized)
            }
            normalized.append(contentsOf: String(character).lowercased())
        }

        return normalized
            .split(separator: " ")
            .map(String.init)
    }

    private static func shouldSeparateBeforeCharacter(at index: Int, in characters: [Character]) -> Bool {
        guard index > characters.startIndex else { return false }

        let current = characters[index]
        let previous = characters[index - 1]
        guard (current.isLetter || current.isNumber),
              (previous.isLetter || previous.isNumber) else {
            return false
        }

        if previous.isNumber && current.isLetter { return true }
        if previous.isLetter && current.isNumber { return true }
        if previous.isLowercase && current.isUppercase { return true }

        if previous.isUppercase,
           current.isUppercase,
           index < characters.index(before: characters.endIndex) {
            let next = characters[index + 1]
            return next.isLowercase
        }

        return false
    }

    private static func appendSeparatorIfNeeded(to string: inout String) {
        guard !string.isEmpty, string.last != " " else { return }
        string.append(" ")
    }
}

#if os(visionOS)
import RealityKit

/// Iterative, resource-bounded traversal for attacker-shaped USDZ/Reality
/// hierarchies. The same boundary is used during import and activation so both
/// newly imported and legacy persisted assets fail closed before recursive stack
/// growth or unbounded `visualBounds` work can reach the immersive UI.
@MainActor
enum CustomEnvironmentEntityTraversal {
    enum Termination: Equatable {
        case completed
        case budgetExceeded
        case cancelled
    }

    struct SearchResult {
        let entity: ModelEntity?
        let termination: Termination
    }

    private struct PendingEntity {
        let entity: Entity
        let depth: Int
        let isInsideLikelyScreenNode: Bool
    }

    static func hierarchyIsWithinBudget(
        _ root: Entity,
        limits: CustomEnvironmentTraversalLimits = .production
    ) -> Bool {
        inspect(root, limits: limits, evaluatesScreenCandidates: false).termination == .completed
    }

    static func findScreenEntity(
        in root: Entity,
        limits: CustomEnvironmentTraversalLimits = .production
    ) -> SearchResult {
        inspect(root, limits: limits, evaluatesScreenCandidates: true)
    }

    private static func inspect(
        _ root: Entity,
        limits: CustomEnvironmentTraversalLimits,
        evaluatesScreenCandidates: Bool
    ) -> SearchResult {
        var pending = [PendingEntity(
            entity: root,
            depth: 0,
            isInsideLikelyScreenNode: false
        )]
        pending.reserveCapacity(min(limits.maximumEntityCount, 256))

        var visitedEntityCount = 0
        var candidateEvaluationCount = 0
        var firstExplicitlyNamedScreen: ModelEntity?
        var bestInheritedCandidate: (entity: ModelEntity?, score: Float) = (nil, -.infinity)

        while let current = pending.popLast() {
            guard !Task.isCancelled else {
                return SearchResult(entity: nil, termination: .cancelled)
            }
            guard current.depth <= limits.maximumDepth,
                  visitedEntityCount < limits.maximumEntityCount else {
                return SearchResult(entity: nil, termination: .budgetExceeded)
            }
            visitedEntityCount += 1

            let isScreenNamedNode = CustomEnvironmentScreenFallbackPolicy
                .isLikelyScreenEntityName(current.entity.name)
            let isInsideScreenGroup = current.isInsideLikelyScreenNode || isScreenNamedNode

            if firstExplicitlyNamedScreen == nil,
               isScreenNamedNode,
               let modelEntity = current.entity as? ModelEntity {
                firstExplicitlyNamedScreen = modelEntity
            } else if evaluatesScreenCandidates,
                      firstExplicitlyNamedScreen == nil,
                      current.isInsideLikelyScreenNode,
                      let modelEntity = current.entity as? ModelEntity {
                guard candidateEvaluationCount < limits.maximumCandidateEvaluations else {
                    return SearchResult(entity: nil, termination: .budgetExceeded)
                }
                candidateEvaluationCount += 1
                let extents = modelEntity.visualBounds(relativeTo: modelEntity).extents
                if let score = CustomEnvironmentScreenFallbackPolicy
                    .inheritedScreenCandidateScore(extents: extents),
                   score > bestInheritedCandidate.score {
                    bestInheritedCandidate = (modelEntity, score)
                }
            }

            let childCount = current.entity.children.count
            guard childCount > 0 else { continue }
            guard current.depth < limits.maximumDepth else {
                return SearchResult(entity: nil, termination: .budgetExceeded)
            }

            // Include already queued siblings in the calculation so a wide graph
            // cannot transiently allocate a stack larger than the total node budget.
            let remainingEntitySlots = limits.maximumEntityCount
                - visitedEntityCount
                - pending.count
            guard childCount <= remainingEntitySlots else {
                return SearchResult(entity: nil, termination: .budgetExceeded)
            }

            for child in current.entity.children.reversed() {
                pending.append(PendingEntity(
                    entity: child,
                    depth: current.depth + 1,
                    isInsideLikelyScreenNode: isInsideScreenGroup
                ))
            }
        }

        return SearchResult(
            entity: firstExplicitlyNamedScreen ?? bestInheritedCandidate.entity,
            termination: .completed
        )
    }
}
#endif
