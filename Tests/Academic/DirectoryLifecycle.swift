import Foundation

@MainActor
final class ControlledDirectoryClient {
    enum Outcome {
        case success([AcademicServiceItem])
        case failure(Error)
        case suspended
    }

    private var outcomes: [Outcome]
    private(set) var calls: [String] = []
    private(set) var completed: Set<Int> = []
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<[AcademicServiceItem], Error>] = [:]
    private var callWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(_ outcomes: [Outcome]) {
        self.outcomes = outcomes
    }

    func fetchAcademicServiceDirectory(expectedAccount: String) async throws -> [AcademicServiceItem] {
        calls.append(expectedAccount)
        let id = nextID
        nextID += 1
        guard !outcomes.isEmpty else { fatalError("missing controlled response for request \(id)") }
        let outcome = outcomes.removeFirst()
        switch outcome {
        case .success(let items):
            completed.insert(id)
            signalWaiters()
            return items
        case .failure(let error):
            completed.insert(id)
            signalWaiters()
            throw error
        case .suspended:
            defer { completed.insert(id) }
            return try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                signalWaiters()
            }
        }
    }

    func waitForCalls(_ count: Int) async {
        if calls.count >= count { return }
        await withCheckedContinuation { continuation in
            callWaiters.append((count, continuation))
        }
    }

    func succeed(_ id: Int, with items: [AcademicServiceItem]) {
        resume(id, with: .success(items))
    }

    func fail(_ id: Int, with error: Error) {
        resume(id, with: .failure(error))
    }

    private func resume(_ id: Int, with result: Result<[AcademicServiceItem], Error>) {
        guard let continuation = pending.removeValue(forKey: id) else {
            fatalError("request \(id) is not suspended")
        }
        continuation.resume(with: result)
    }

    private func signalWaiters() {
        var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in callWaiters {
            if calls.count >= waiter.target {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        callWaiters = remaining
    }
}

@MainActor
final class SessionStore {
    enum Phase: Equatable {
        case loggedIn
        case loggedOut
    }

    struct User {
        let sid: String
        let uid = "account-without-student-id"
    }

    var phase: Phase = .loggedIn
    var user: User?
    var requestEpoch = UUID()
    let client: ControlledDirectoryClient

    init(client: ControlledDirectoryClient, sid: String) {
        self.client = client
        self.user = User(sid: sid)
    }

    func waitForRecovery() async {}
    func silentRelogin(authenticationRequired: Bool) async -> Bool { false }

    func switchAccount(to sid: String) {
        user = User(sid: sid)
        requestEpoch = UUID()
    }
}

@MainActor
final class PortalRepository {
    let session: SessionStore
    private var accountGeneration = UUID()
    private var loadedForSID: String?
    private var loadedForEpoch: UUID?
    private(set) var academicServices: [AcademicServiceItem] = []
    private(set) var academicServicesState: LoadState = .idle
    private(set) var academicServicesError: String?
    private var academicServicesRequest = UUID()

    init(session: SessionStore) {
        self.session = session
    }

    private var user: SessionStore.User?
    var hasCurrentLiveActivityAccount: Bool {
        loadedForEpoch == session.requestEpoch && loadedForSID == currentAccountKey && session.phase == .loggedIn
    }
    // Production request identity and recovery

    func ensureLoadedForCurrentUser() async {
        let sid = currentAccountKey ?? ""
        let epoch = session.requestEpoch
        guard loadedForSID != sid || loadedForEpoch != epoch else { return }
        accountGeneration = UUID()
        academicServices = []
        academicServicesState = .idle
        academicServicesError = nil
        academicServicesRequest = UUID()
        loadedForSID = sid
        loadedForEpoch = epoch
    }

}

extension PortalRepository {
    // Production directory read
}

func service(_ id: String, _ title: String) -> AcademicServiceItem {
    AcademicServiceItem(id: id, title: title, category: "教务", path: id, url: nil)
}

func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
    if !condition() { fatalError(message()) }
}

func requireEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    if actual != expected {
        fatalError("\(label): expected \(expected), got \(actual)")
    }
}

@main
@MainActor
struct AcademicDirectoryLifecycleTests {
    static func makeRepository(outcomes: [ControlledDirectoryClient.Outcome], sid: String = "A-2026001") -> (ControlledDirectoryClient, SessionStore, PortalRepository) {
        let client = ControlledDirectoryClient(outcomes)
        let session = SessionStore(client: client, sid: sid)
        let repository = PortalRepository(session: session)
        return (client, session, repository)
    }

    static func testMissingStudentID() async {
        let (client, _, repository) = makeRepository(outcomes: [], sid: "")
        await repository.loadAcademicServices()
        let message = "当前账号未提供学号，无法读取教务目录。"
        requireEqual(client.calls, [String](), "missing sid should not call network")
        requireEqual(repository.academicServices, [AcademicServiceItem](), "missing sid should clear services")
        requireEqual(repository.academicServicesState, LoadState.failed(message), "missing sid state")
        requireEqual(repository.academicServicesError, message, "missing sid error")
    }

    static func testDuplicateAndForcedRetry() async {
        let first = service("first", "第一版目录")
        let second = service("second", "第二版目录")
        let (client, _, repository) = makeRepository(outcomes: [.suspended, .success([second])])

        let initial = Task { await repository.loadAcademicServices() }
        await client.waitForCalls(1)
        await repository.loadAcademicServices()
        requireEqual(client.calls, ["A-2026001"], "loading duplicate should be ignored")
        requireEqual(repository.academicServicesState, .loading, "initial loading state")

        client.succeed(0, with: [first])
        await initial.value
        requireEqual(repository.academicServices, [first], "initial services")
        requireEqual(repository.academicServicesState, .loaded, "initial loaded state")

        await repository.loadAcademicServices()
        requireEqual(client.calls.count, 1, "loaded read should be reused")

        await repository.loadAcademicServices(force: true)
        requireEqual(client.calls, ["A-2026001", "A-2026001"], "forced read should call again")
        requireEqual(repository.academicServices, [second], "forced read should replace services")
        requireEqual(repository.academicServicesState, .loaded, "forced read loaded state")
        requireEqual(repository.academicServicesError, nil, "forced read should clear error")
    }

    static func testCancellationAfterNetworkReturns() async {
        let late = service("late", "取消后返回")
        let (client, _, repository) = makeRepository(outcomes: [.suspended])

        let request = Task { await repository.loadAcademicServices() }
        await client.waitForCalls(1)
        request.cancel()
        client.succeed(0, with: [late])
        await request.value

        require(client.completed.contains(0), "network call should have returned")
        requireEqual(repository.academicServices, [AcademicServiceItem](), "cancelled late result must be ignored")
        requireEqual(repository.academicServicesState, .idle, "cancelled read should not stay loading")
        requireEqual(repository.academicServicesError, nil, "cancelled read should not report error")
    }

    static func testOlderRequestCannotOverwriteNewer() async {
        let old = service("old", "旧请求")
        let fresh = service("new", "新请求")
        let (client, _, repository) = makeRepository(outcomes: [.suspended, .suspended])

        let older = Task { await repository.loadAcademicServices(force: true) }
        await client.waitForCalls(1)
        let newer = Task { await repository.loadAcademicServices(force: true) }
        await client.waitForCalls(2)

        client.succeed(0, with: [old])
        await older.value
        requireEqual(repository.academicServices, [AcademicServiceItem](), "older late result must not replace newer request")
        requireEqual(repository.academicServicesState, .loading, "newer request should remain loading")

        client.succeed(1, with: [fresh])
        await newer.value
        requireEqual(repository.academicServices, [fresh], "newer request should commit")
        requireEqual(repository.academicServicesState, .loaded, "newer request loaded state")
        require(client.completed == Set([0, 1]), "both network calls should have returned")
    }

    static func testOldFailureAfterSuccess() async {
        let fresh = service("fresh", "新请求已完成")
        let (client, _, repository) = makeRepository(outcomes: [.suspended, .success([fresh])])
        let older = Task { await repository.loadAcademicServices() }
        await client.waitForCalls(1)
        await repository.loadAcademicServices(force: true)
        client.fail(0, with: NetworkError(message: "迟到的失败"))
        await older.value
        requireEqual(repository.academicServices, [fresh], "late failure overwrote new menu")
        requireEqual(repository.academicServicesState, .loaded, "late failure overwrote loaded state")
        requireEqual(repository.academicServicesError, nil, "late failure overwrote newer success")
    }

    static func testAccountSwitchRejectsLateResponse() async {
        let oldAccount = service("old-account", "旧账号目录")
        let newAccount = service("new-account", "新账号目录")
        let (client, session, repository) = makeRepository(outcomes: [.suspended, .suspended])

        let older = Task { await repository.loadAcademicServices() }
        await client.waitForCalls(1)

        session.switchAccount(to: "B-2026002")
        let newer = Task { await repository.loadAcademicServices() }
        await client.waitForCalls(2)
        requireEqual(client.calls, ["A-2026001", "B-2026002"], "account-scoped requests")

        client.succeed(0, with: [oldAccount])
        await older.value
        requireEqual(repository.academicServices, [AcademicServiceItem](), "old account response must not leak")
        requireEqual(repository.academicServicesState, .loading, "new account request should remain loading")

        client.succeed(1, with: [newAccount])
        await newer.value
        requireEqual(repository.academicServices, [newAccount], "new account response should commit")
        requireEqual(repository.academicServicesState, .loaded, "new account loaded state")
    }

    static func testFailureKeepsExistingMenu() async {
        let existing = service("existing", "已有目录")
        let failure = NetworkError(message: "目录暂时不可用")
        let (client, _, repository) = makeRepository(outcomes: [.success([existing]), .failure(failure)])

        await repository.loadAcademicServices()
        requireEqual(repository.academicServices, [existing], "initial menu")
        await repository.loadAcademicServices(force: true)

        requireEqual(client.calls.count, 2, "forced retry calls")
        requireEqual(repository.academicServices, [existing], "failed retry must preserve existing menu")
        requireEqual(repository.academicServicesError, "目录暂时不可用", "failed retry error")
        requireEqual(repository.academicServicesState, .loaded, "failed retry with existing menu stays loaded")
    }

    static func main() async {
        await testMissingStudentID()
        await testDuplicateAndForcedRetry()
        await testCancellationAfterNetworkReturns()
        await testOlderRequestCannotOverwriteNewer()
        await testOldFailureAfterSuccess()
        await testAccountSwitchRejectsLateResponse()
        await testFailureKeepsExistingMenu()
        print("Academic directory lifecycle: 7 scenarios passed")
    }
}