import Foundation

/// What the changes view is doing and has to show, from the loads it has begun and finished.
/// Feedback waits for `progressDelay`, so a load that is quick never flashes, and a refresh keeps
/// the last result on screen.
public struct DiffLoadState: Equatable, Sendable {
    public static let progressDelay = Duration.milliseconds(300)

    public enum Screen: Equatable, Sendable {
        /// The first load, not yet slow enough to say so.
        case blank
        case loading
        case failed(WorkingTreeDiff.Failure)
        case empty
        case files(WorkingTreeDiff)
    }

    private var result: Result<WorkingTreeDiff, WorkingTreeDiff.Failure>?
    private var isLoading = false
    private var isSlow = false
    /// Loads begun and the number of the last one finished. A load numbered above `started` at some
    /// moment began after it.
    public private(set) var started = 0
    public private(set) var completed = 0

    public init() {}

    public var diff: WorkingTreeDiff? {
        if case .success(let diff)? = result { diff } else { nil }
    }

    public var screen: Screen {
        switch result {
        case nil: isLoading && isSlow ? .loading : .blank
        case .failure(let failure)?: .failed(failure)
        case .success(let diff)?: diff.isEmpty ? .empty : .files(diff)
        }
    }

    /// A slow load over something already shown: the small busy mark.
    public var isRefreshing: Bool { result != nil && isLoading && isSlow }

    public mutating func began() {
        started += 1
        isLoading = true
        isSlow = false
    }

    /// `progressDelay` passed since the load numbered `load` began, and it is still going.
    public mutating func slowed(load: Int) {
        if isLoading && load == started { isSlow = true }
    }

    public mutating func finished(_ outcome: Result<WorkingTreeDiff, any Error>) {
        completed = started
        isLoading = false
        isSlow = false
        let next = outcome.mapError(Self.failure)
        // The same answer again leaves what is on screen alone.
        if next != result { result = next }
    }

    static func failure(_ error: any Error) -> WorkingTreeDiff.Failure {
        error as? WorkingTreeDiff.Failure ?? .git(error.localizedDescription)
    }
}

extension WorkingTreeDiff.Failure {
    public var title: String {
        switch self {
        case .unreadable: "Can’t read this folder"
        case .notRepository: "Not a Git repository"
        case .git: "Git couldn’t list the changes"
        }
    }

    public var explanation: String {
        switch self {
        case .unreadable: "It may have moved or been deleted, or Parabolic may not have permission to open it."
        case .notRepository: "Changes are shown for folders under Git. Run git init here to start."
        case .git: "Try again. The details say what Git reported."
        }
    }

    /// What git printed, for people who want it.
    public var detail: String? {
        if case .git(let reason) = self { reason } else { nil }
    }
}

/// A file an agent's edit pointed at, kept until a load that began after the request has had its
/// say. Each request is its own, so asking for the same file twice shows it twice, and nothing that
/// happens to the folder later brings an old request back.
public struct DiffReveal: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case show(FileDiff)
        case missing(path: String)
    }

    private var pending: (reveal: ChangeReveal, after: Int)?

    public init() {}

    public mutating func ask(_ reveal: ChangeReveal, loadsStarted: Int) {
        pending = (reveal, loadsStarted)
    }

    /// The file when it is in what `state` shows. Otherwise the request is over once a load that
    /// began after it has finished: with the news that the file isn't there, or with nothing when
    /// that load failed, since the failure is already on screen.
    public mutating func resolve(in state: DiffLoadState) -> Outcome? {
        guard let pending else { return nil }
        if let file = state.diff?.file(at: pending.reveal.path) {
            self.pending = nil
            return .show(file)
        }
        guard state.completed > pending.after else { return nil }
        self.pending = nil
        return state.diff == nil ? nil : .missing(path: pending.reveal.path)
    }

    /// Whether this request is still waiting for its answer.
    public func isWaiting(for reveal: ChangeReveal) -> Bool { pending?.reveal == reveal }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pending?.reveal == rhs.pending?.reveal && lhs.pending?.after == rhs.pending?.after
    }
}
