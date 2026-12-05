public struct XVFHealthStabilizer: Sendable {
    private let observationsToCommit: Int
    private var committed: XVFHealthDecision?
    private var candidate: XVFHealthDecision?
    private var candidateCount = 0

    public init(observationsToCommit: Int = 2) {
        self.observationsToCommit = max(1, observationsToCommit)
    }

    public mutating func observe(
        _ decision: XVFHealthDecision
    ) -> XVFHealthDecision {
        guard let committed else {
            self.committed = decision
            return decision
        }
        if committed.state == decision.state,
           committed.reason == decision.reason {
            self.committed = decision
            candidate = nil
            candidateCount = 0
            return decision
        }
        if candidate?.state == decision.state,
           candidate?.reason == decision.reason {
            candidateCount += 1
        } else {
            candidate = decision
            candidateCount = 1
        }
        guard candidateCount >= observationsToCommit else {
            return XVFHealthDecision(
                state: committed.state,
                reason: committed.reason,
                warnings: decision.warnings
            )
        }
        self.committed = decision
        candidate = nil
        candidateCount = 0
        return decision
    }

    public mutating func reset() {
        committed = nil
        candidate = nil
        candidateCount = 0
    }
}
