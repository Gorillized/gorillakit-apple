import XCTest
@testable import GorillaKitAuth

// Connecting an AI agent from the sign-in window: the Agent row, the
// code step, the approval and its outcome, driven against a stubbed
// server; and the client's calls for an app's own "Connected agents".
@MainActor
final class AgentConnectTests: XCTestCase {
    private var keychainService: String!
    private let baseURL = URL(string: "https://auth.test")!
    private let principalID = UUID()

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? keychain.deleteAll()
        URLProtocolStub.clear()
    }

    // MARK: - The row

    func testTheAgentRowShowsOnlyWhenTheProjectListsAgent() async {
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data("""
                {"methods":["apple","magic_link","agent"],"google_client_ids":[],
                 "agent_connect_url":"https://auth.test/ui/connect","agent_doc_url":"https://auth.test/auth.md"}
                """.utf8))
        }
        let vm = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in })
        XCTAssertFalse(vm.showsAgentRow, "nothing is known before auth answers")
        await vm.loadOptions()
        XCTAssertTrue(vm.showsAgentRow)
        XCTAssertEqual(vm.agentDocURL, "https://auth.test/auth.md")
        XCTAssertEqual(vm.methods, [.apple, .magicLink], "agent is no way to sign in")
        XCTAssertEqual(vm.rows, [.apple])
        vm.show(.signUp)
        XCTAssertFalse(vm.showsAgentRow, "the row is the Sign in view's")

        // The app's own list of rows does not hide it.
        let chosen = AuthScreenViewModel(auth: makeClient(), methods: [.passkey], onComplete: { _ in })
        await chosen.loadOptions()
        XCTAssertTrue(chosen.showsAgentRow)

        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data(#"{"methods":["apple","magic_link"],"google_client_ids":[]}"#.utf8))
        }
        let without = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in })
        await without.loadOptions()
        XCTAssertFalse(without.showsAgentRow)
        XCTAssertNil(without.agentDocURL)
    }

    func testNoAgentRowWhenAuthCannotBeReached() async {
        URLProtocolStub.reset { _ in .init(statusCode: 503, data: Data()) }
        let vm = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in })
        await vm.loadOptions()
        XCTAssertEqual(vm.methods, [.apple, .google, .passkey, .magicLink, .password])
        XCTAssertFalse(vm.showsAgentRow)
    }

    func testTheRowOpensTheCodeStepAndUseAnotherWayLeavesIt() {
        let vm = makeViewModel()
        vm.connectAgent()
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.agentLeave, .anotherWay)
        vm.agentCodeChanged(to: "bcdf")
        vm.leaveAgent()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertTrue(vm.agentCode.isEmpty)
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
    }

    // MARK: - The code

    func testCodeNormalisationAndFormatting() {
        for (typed, letters, shown) in [
            ("", "", ""),
            ("b", "B", "B"),
            ("bcdf", "BCDF", "BCDF"),
            ("bcdfg", "BCDFG", "BCDF-G"),
            ("bcdf-ghjk", "BCDFGHJK", "BCDF-GHJK"),
            ("  bcdf ghjk  ", "BCDFGHJK", "BCDF-GHJK"),
            ("BCDF\u{2013}GHJK", "BCDFGHJK", "BCDF-GHJK"),
            ("b c d f g h j k l m", "BCDFGHJK", "BCDF-GHJK"),
            ("BCDF-", "BCDF", "BCDF"),
            ("12-34", "", ""),
        ] {
            let code = AgentUserCode(typed)
            XCTAssertEqual(code.letters, letters, typed)
            XCTAssertEqual(code.formatted, shown, typed)
        }
        XCTAssertTrue(AgentUserCode("bcdfghjk").isComplete)
        XCTAssertFalse(AgentUserCode("bcdfghj").isComplete)
    }

    func testTypingCleansTheCodeAndSendsNothing() async {
        let vm = makeViewModel()
        vm.connectAgent()
        vm.agentCodeChanged(to: "bcdf ghjk")
        XCTAssertEqual(vm.agentCode.formatted, "BCDF-GHJK")
        // Deleting back over the dash works.
        vm.agentCodeChanged(to: "BCDF-")
        XCTAssertEqual(vm.agentCode.formatted, "BCDF")
        // Fewer than eight letters are not sent.
        await vm.continueWithAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
    }

    func testACodeTheAppPassesInStillNeedsContinueAndAllow() async throws {
        try await seed()
        serve()
        let client = makeClient()
        let vm = makeViewModel(client: client, mode: .connectAgent, agentCode: "bcdf-ghjk")
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.agentCode.formatted, "BCDF-GHJK")
        await Task.yield()
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty, "a code alone sends nothing")

        await vm.continueWithAgentCode()
        guard case .agentApproval = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertNil(request(to: "/v1/agent/device/approve"), "looking is not allowing")
    }

    // MARK: - Not signed in

    func testNotSignedInKeepsTheCodeThroughSignInAndTermsThenAsks() async {
        let termsAsked = CallCounter()
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/sessions/apple":
                if termsAsked.next() == 1 { return self.termsRequired() }
                return .init(statusCode: 200, data: self.sessionOK())
            case "/v1/sessions/terms":
                return .init(statusCode: 200, data: self.sessionOK())
            default:
                return self.agentRoutes(request)
            }
        }
        var completed: Session?
        var outcome: AgentConnectOutcome?
        let vm = makeViewModel(offered: true, onComplete: { completed = $0 })
        vm.onAgentOutcome = { outcome = $0 }
        vm.connectAgent()
        vm.agentCodeChanged(to: "bcdf ghjk")

        // Continue with nobody signed in: the Sign in view, saying why.
        await vm.continueWithAgentCode()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertTrue(vm.signingInForAgent)
        XCTAssertFalse(vm.showsAgentRow)
        XCTAssertEqual(vm.agentCode.letters, "BCDFGHJK", "the code is kept")
        XCTAssertNil(vm.error)
        XCTAssertNil(request(to: "/v1/agent/device/request"), "nothing was asked without a session")

        // The sign-in stops for the terms; the code is still kept.
        await vm.signInWithApple()
        guard case .terms = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(vm.termsAreForAgent)
        XCTAssertEqual(vm.agentCode.letters, "BCDFGHJK")
        vm.setTermsTicked(true)
        await vm.agreeToTerms()

        // Signed in: straight to the approval, and the window stays.
        guard case .agentApproval(let approval) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(approval.name, "Claude")
        XCTAssertEqual(approval.account, "pat@example.com")
        XCTAssertFalse(vm.signingInForAgent)
        XCTAssertNil(completed, "the window is not finished yet")
        XCTAssertNil(vm.activity)
        let asked = request(to: "/v1/agent/device/request")
        XCTAssertEqual(asked?.value(forHTTPHeaderField: "Authorization"), "Bearer a")
        XCTAssertEqual(body(of: "/v1/agent/device/request")?["user_code"] as? String, "BCDFGHJK")
        XCTAssertNil(request(to: "/v1/agent/device/approve"), "signing in allows nothing")

        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
        XCTAssertEqual(outcome, .connected(name: "Claude"))
        XCTAssertNil(completed)
        vm.finishAgent()
        XCTAssertEqual(completed?.principalID, principalID, "Done reports the session")
    }

    func testBackToTheCodeLeavesTheSignIn() async {
        serve()
        let vm = makeViewModel(offered: true)
        vm.connectAgent()
        vm.agentCodeChanged(to: "BCDFGHJK")
        await vm.continueWithAgentCode()
        XCTAssertTrue(vm.signingInForAgent)
        vm.backToAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertFalse(vm.signingInForAgent)
        XCTAssertEqual(vm.agentCode.letters, "BCDFGHJK")
    }

    func testClosingAfterTheSignInReportsTheSession() async {
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/sessions/apple": return .init(statusCode: 200, data: self.sessionOK())
            case "/v1/agent/device/request": return self.problem(404, "E_AUTH_AGENT_USER_CODE_INVALID")
            default: return self.agentRoutes(request)
            }
        }
        var completed: Session?
        var cancelled = false
        let vm = makeViewModel(offered: true, onComplete: { completed = $0 }, onCancel: { cancelled = true })
        vm.connectAgent()
        vm.agentCodeChanged(to: "BCDFGHJK")
        await vm.continueWithAgentCode()
        await vm.signInWithApple()

        // Signed in, and the code was wrong: the code step, no loop
        // back to the sign-in.
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.error, .agentUserCodeInvalid)
        XCTAssertNil(completed)
        XCTAssertEqual(vm.agentLeave, .cancel)
        vm.cancel()
        XCTAssertEqual(completed?.principalID, principalID)
        XCTAssertFalse(cancelled)
    }

    // MARK: - Signed in

    func testSignedInGoesStraightToTheApproval() async throws {
        try await seed()
        serve()
        let client = makeClient()
        try await client.restoreSession()
        let vm = makeViewModel(client: client, mode: .connectAgent)
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.agentLeave, .cancel)
        vm.agentCodeChanged(to: "bcdf-ghjk")
        await vm.continueWithAgentCode()

        guard case .agentApproval(let approval) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(approval.name, "Claude")
        XCTAssertEqual(approval.agentID, "claude-desktop")
        XCTAssertEqual(approval.agentVersion, "1.2")
        XCTAssertEqual(approval.requestedIP, "203.0.113.9")
        XCTAssertEqual(approval.tools, [
            AgentTool(pattern: "gkit.dives.read", label: "Read your dives and plans"),
            AgentTool(pattern: "gkit.plans.write"),
        ])
        XCTAssertEqual(approval.account, "pat@example.com")
        XCTAssertNil(approval.blocked)
        XCTAssertFalse(vm.signingInForAgent)
    }

    func testAllowConnectsAndDoneClosesTheWindow() async throws {
        let vm = try await approval()
        var outcome: AgentConnectOutcome?
        vm.onAgentOutcome = { outcome = $0 }
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
        XCTAssertEqual(outcome, .connected(name: "Claude"))
        XCTAssertTrue(vm.agentCode.isEmpty, "the code is dropped once answered")
        let sent = body(of: "/v1/agent/device/approve")
        XCTAssertEqual(sent?["user_code"] as? String, "BCDFGHJK")
        XCTAssertEqual(sent?["allow"] as? Bool, true)
    }

    func testDenyConnectsNothing() async throws {
        let vm = try await approval()
        await vm.denyAgent()
        XCTAssertEqual(vm.state, .agentDone(.denied))
        XCTAssertEqual(body(of: "/v1/agent/device/approve")?["allow"] as? Bool, false)
    }

    // MARK: - Permissions that can be turned off

    private nonisolated func choices(_ request: URLRequest) -> URLProtocolStub.StubbedResponse? {
        guard request.url?.path == "/v1/agent/device/request" else { return nil }
        return .init(statusCode: 200, data: Data("""
            {"name":"Claude","agent_id":"claude-desktop","agent_version":"1.2",
             "tools":[{"pattern":"gkit.dives.read","label":"Read dives","required":true},
                      {"pattern":"gkit.plans.read","label":"Read plans","required":false},
                      {"pattern":"gkit.plans.write","label":"Add dive plans"}],
             "requested_at":"2026-12-23T10:00:00Z","expires_in":472}
            """.utf8))
    }

    func testEveryPermissionStartsOnAndAPlainAllowSendsNoTools() async throws {
        let vm = try await approval(first: choices)
        guard case .agentApproval(let asked) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(asked.tools.map(\.required), [true, false, false], "absent means not required")
        XCTAssertTrue(asked.declined.isEmpty)
        XCTAssertEqual(asked.granted.count, 3)
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
        let sent = try XCTUnwrap(body(of: "/v1/agent/device/approve"))
        XCTAssertEqual(sent["allow"] as? Bool, true)
        XCTAssertNil(sent["tools"], "with nothing turned off the answer is the one today's server knows")
        XCTAssertEqual(Set(sent.keys), ["user_code", "allow"])
        XCTAssertTrue(vm.agentDeclined.isEmpty)
    }

    func testAllowSendsOnlyWhatIsStillTicked() async throws {
        let vm = try await approval(first: choices)
        vm.setAgentTool("gkit.plans.write", on: false)
        // A required permission stays on, and so does one that was
        // not asked for.
        vm.setAgentTool("gkit.dives.read", on: false)
        vm.setAgentTool("gkit.everything", on: false)
        guard case .agentApproval(let asked) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(asked.declined, ["gkit.plans.write"])
        XCTAssertEqual(asked.granted.map(\.pattern), ["gkit.dives.read", "gkit.plans.read"])

        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
        let sent = try XCTUnwrap(body(of: "/v1/agent/device/approve"))
        XCTAssertEqual(sent["allow"] as? Bool, true)
        XCTAssertEqual(sent["tools"] as? [String], ["gkit.dives.read", "gkit.plans.read"])
        XCTAssertEqual(vm.agentDeclined.map(\.pattern), ["gkit.plans.write"], "the last step says what was left out")
    }

    func testAPermissionTurnedBackOnIsAPlainAllowAndDenySendsNoTools() async throws {
        let vm = try await approval(first: choices)
        vm.setAgentTool("gkit.plans.read", on: false)
        vm.setAgentTool("gkit.plans.read", on: true)
        await vm.allowAgent()
        XCTAssertNil(body(of: "/v1/agent/device/approve")?["tools"])

        let denied = try await approval(first: choices)
        denied.setAgentTool("gkit.plans.read", on: false)
        await denied.denyAgent()
        let sent = try XCTUnwrap(body(of: "/v1/agent/device/approve"))
        XCTAssertEqual(sent["allow"] as? Bool, false)
        XCTAssertNil(sent["tools"])
        XCTAssertTrue(denied.agentDeclined.isEmpty)
    }

    func testWithNothingLeftTickedThereIsNothingToAllow() async throws {
        let vm = try await approval()
        vm.setAgentTool("gkit.dives.read", on: false)
        vm.setAgentTool("gkit.plans.write", on: false)
        guard case .agentApproval(let asked) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(asked.granted.isEmpty)
        await vm.allowAgent()
        guard case .agentApproval = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertNil(request(to: "/v1/agent/device/approve"), "an allow of nothing is not sent")
    }

    func testTheApprovalsModelAlone() {
        var approval = AgentApproval(
            name: "Claude", agentID: "a", agentVersion: "1",
            tools: [AgentTool(pattern: "x", label: "X", required: true), AgentTool(pattern: "y", label: "")],
            requestedAt: Date())
        XCTAssertEqual(approval.tools[1].title, "y", "with no label the pattern is shown")
        XCTAssertTrue(approval.isOn(approval.tools[0]))
        approval.setTool("x", on: false)
        XCTAssertTrue(approval.declined.isEmpty)
        approval.setTool("y", on: false)
        XCTAssertFalse(approval.isOn(approval.tools[1]))
        XCTAssertEqual(approval.granted.map(\.pattern), ["x"])
    }

    // MARK: - Permissions that changed under the person

    private nonisolated func request(tools: String) -> URLProtocolStub.StubbedResponse {
        .init(statusCode: 200, data: Data("""
            {"name":"Claude","agent_id":"claude-desktop","agent_version":"1.2","tools":\(tools),
             "requested_at":"2026-12-23T10:00:00Z","requested_ip":"203.0.113.9","expires_in":472}
            """.utf8))
    }

    // The project's permissions changed while the approval was open:
    // what the person left ticked is refused with
    // E_AUTH_AGENT_TOOLS_INVALID and the request stays open. The
    // window looks it up again, draws the new ticks, keeps what was
    // turned off where it still can be, and says the permissions
    // changed; the next Allow goes through.
    func testAStaleChoiceIsLookedUpAgainAndSaysThePermissionsChanged() async throws {
        let lookups = CallCounter()
        let approvals = CallCounter()
        let vm = try await approval(first: { request in
            switch request.url?.path {
            case "/v1/agent/device/request":
                // First the old list; after the refusal the new one,
                // where plans.read has become required.
                return lookups.next() == 1
                    ? self.request(tools: #"[{"pattern":"gkit.dives.read","label":"Read dives","required":true},{"pattern":"gkit.plans.read","label":"Read plans"},{"pattern":"gkit.plans.write","label":"Add dive plans"}]"#)
                    : self.request(tools: #"[{"pattern":"gkit.dives.read","label":"Read dives","required":true},{"pattern":"gkit.plans.read","label":"Read plans","required":true},{"pattern":"gkit.plans.write","label":"Add dive plans"}]"#)
            case "/v1/agent/device/approve":
                return approvals.next() == 1 ? self.problem(400, "E_AUTH_AGENT_TOOLS_INVALID") : nil
            default:
                return nil
            }
        })
        vm.setAgentTool("gkit.plans.read", on: false)
        vm.setAgentTool("gkit.plans.write", on: false)
        await vm.allowAgent()

        guard case .agentApproval(let again) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(lookups.count, 2, "the request was looked up again")
        XCTAssertTrue(again.changed)
        XCTAssertTrue(again.choosable)
        XCTAssertEqual(again.tools.map(\.required), [true, true, false])
        XCTAssertEqual(again.declined, ["gkit.plans.write"], "what can still be off stays off; what became required is on")
        XCTAssertNil(vm.error, "not a dead-end error")
        XCTAssertEqual(
            AgentApprovalView.message(for: again, error: vm.error), AuthScreenStrings.agentToolsChanged)

        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
        let sent = URLProtocolStub.recordedRequests().filter { $0.url?.path == "/v1/agent/device/approve" }
        XCTAssertEqual(sent.count, 2)
        let last = try XCTUnwrap((try JSONSerialization.jsonObject(with: sent[1].httpBody ?? Data())) as? [String: Any])
        XCTAssertEqual(last["tools"] as? [String], ["gkit.dives.read", "gkit.plans.read"])
    }

    // A choice refused twice for the same list cannot be made here:
    // the ticks lock, and Allow sends the request as it was asked.
    func testAChoiceRefusedTwiceLocksTheTicksSoAllowStillWorks() async throws {
        let approvals = CallCounter()
        let vm = try await approval(first: { request in
            switch request.url?.path {
            case "/v1/agent/device/request":
                return self.request(tools: #"[{"pattern":"a","label":"A"},{"pattern":"b","label":"B"}]"#)
            case "/v1/agent/device/approve":
                let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
                _ = approvals.next()
                return sent?["tools"] != nil ? self.problem(400, "E_AUTH_AGENT_TOOLS_INVALID") : nil
            default:
                return nil
            }
        })
        vm.setAgentTool("b", on: false)
        await vm.allowAgent()
        guard case .agentApproval(let once) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(once.changed && once.choosable)
        XCTAssertEqual(once.declined, ["b"])

        await vm.allowAgent()
        guard case .agentApproval(let twice) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(twice.choosable)
        XCTAssertTrue(twice.declined.isEmpty)
        XCTAssertEqual(
            AgentApprovalView.message(for: twice, error: vm.error), AuthScreenStrings.agentToolsFixed)
        vm.setAgentTool("b", on: false)
        guard case .agentApproval(let locked) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(locked.declined.isEmpty, "a locked tick does not turn off")

        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
        XCTAssertEqual(approvals.count, 3)
    }

    // The stale request is gone by the time it is looked up again.
    func testAStaleChoiceWhoseRequestIsGoneSaysExpired() async throws {
        let lookups = CallCounter()
        let vm = try await approval(first: { request in
            switch request.url?.path {
            case "/v1/agent/device/request":
                return lookups.next() == 1
                    ? self.request(tools: #"[{"pattern":"a"},{"pattern":"b"}]"#)
                    : self.problem(404, "E_AUTH_AGENT_USER_CODE_INVALID")
            case "/v1/agent/device/approve":
                return self.problem(400, "E_AUTH_AGENT_TOOLS_INVALID")
            default:
                return nil
            }
        })
        vm.setAgentTool("b", on: false)
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.expired))
    }

    // Which permissions are required cannot be read (`required` is
    // not true or false): nothing may be turned off, so no answer can
    // leave a required one out, and a plain Allow works.
    func testWhenRequiredCannotBeReadNothingCanBeTurnedOff() async throws {
        let vm = try await approval(first: { request in
            request.url?.path == "/v1/agent/device/request"
                ? self.request(tools: #"[{"pattern":"a","label":"A","required":"yes"},{"pattern":"b","label":"B"}]"#)
                : nil
        })
        guard case .agentApproval(let asked) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(asked.choosable)
        XCTAssertFalse(asked.canTurnOff(asked.tools[1]))
        vm.setAgentTool("b", on: false)
        guard case .agentApproval(let after) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(after.declined.isEmpty)
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
        XCTAssertNil(body(of: "/v1/agent/device/approve")?["tools"])
    }

    // MARK: - Switch account

    // "Switch account" signs the person out of the app, so it asks
    // first; until they say so nobody is signed out.
    func testSwitchAccountAsksBeforeItSignsOut() async throws {
        let vm = try await approval(first: { request in
            request.url?.path == "/v1/sessions/revoke" ? .init(statusCode: 200, data: Data("{}".utf8)) : nil
        })
        await vm.switchAccountForAgent()
        guard case .agentApproval = vm.state else { return XCTFail("signed out without asking: \(vm.state)") }
        XCTAssertNil(request(to: "/v1/sessions/revoke"))

        vm.askSwitchAccount()
        XCTAssertTrue(vm.agentSwitchAsked)
        vm.cancelSwitchAccount()
        XCTAssertFalse(vm.agentSwitchAsked)
        guard case .agentApproval = vm.state else { return XCTFail("state is \(vm.state)") }

        vm.askSwitchAccount()
        await vm.switchAccountForAgent()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertTrue(vm.signingInForAgent, "the agent's code is kept for the next account")
        XCTAssertFalse(vm.agentSwitchAsked)
    }

    // Allow gives something away: Return never presses it, nor Deny,
    // nor the two buttons of the sign-out question.
    func testReturnPressesNeitherAllowNorDeny() {
        let buttons = AgentApprovalView.answerButtons(
            allowBusy: false, denyBusy: false, allowDimmed: false, denyDimmed: false, width: nil, height: 44,
            allow: {}, deny: {})
        XCTAssertFalse(buttons.allow.pressesOnReturn)
        XCTAssertFalse(buttons.deny.pressesOnReturn)
        XCTAssertEqual(buttons.allow.identifier, "auth.primary")
        // An ordinary main button does take Return.
        XCTAssertTrue(MainButton(title: "Continue", identifier: "x", action: {}).pressesOnReturn)
    }

    // MARK: - Refusals

    func testAWrongCodeEmptiesTheFieldAndSaysSoOnce() async throws {
        try await seed()
        URLProtocolStub.reset { _ in self.problem(404, "E_AUTH_AGENT_USER_CODE_INVALID") }
        let vm = makeViewModel(mode: .connectAgent, agentCode: "BCDFGHJK")
        await vm.continueWithAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.error, .agentUserCodeInvalid)
        XCTAssertEqual(vm.error?.errorDescription, AuthScreenStrings.agentCodeWrong)
        XCTAssertTrue(vm.agentCode.isEmpty)
        // Typing again clears it.
        vm.agentCodeChanged(to: "b")
        XCTAssertNil(vm.error)
    }

    func testACodeThatExpiredBeforeTheAnswerSaysExpired() async throws {
        let vm = try await approval { request in
            request.url?.path == "/v1/agent/device/approve"
                ? self.problem(404, "E_AUTH_AGENT_USER_CODE_INVALID") : nil
        }
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.expired))
        vm.enterAnotherAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
    }

    func testARequestPastItsTimeExpiresWithoutAsking() async throws {
        let clock = TestClock()
        let vm = try await approval(clock: clock)
        clock.advance(by: 471)
        XCTAssertFalse(vm.expireAgentIfDue(), "it had 472 seconds left")
        clock.advance(by: 2)
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.expired))
        XCTAssertNil(request(to: "/v1/agent/device/approve"), "a dead request is not sent")
    }

    func testTooManyTriesSaysHowLongToWaitAndKeepsTheCode() async throws {
        try await seed()
        URLProtocolStub.reset { _ in
            .init(statusCode: 429, data: problemJSON(code: "E_AUTH_RATE_LIMITED"),
                  headers: ["Content-Type": "application/problem+json", "Retry-After": "300"])
        }
        let vm = makeViewModel(mode: .connectAgent, agentCode: "BCDFGHJK")
        await vm.continueWithAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.error, .rateLimited(retryAfter: 300))
        XCTAssertEqual(vm.error?.errorDescription, AuthError.waitMessage(300))
        XCTAssertTrue(AuthError.waitMessage(300).contains("5"))
        XCTAssertEqual(vm.agentCode.letters, "BCDFGHJK")
    }

    func testANetworkErrorKeepsTheCode() async throws {
        try await seed()
        URLProtocolStub.reset { _ in .init(statusCode: 502, data: Data()) }
        let vm = makeViewModel(mode: .connectAgent, agentCode: "BCDFGHJK")
        await vm.continueWithAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.error, .unexpectedStatus(status: 502, code: nil))
        XCTAssertEqual(vm.agentCode.letters, "BCDFGHJK")

        let vmAtApproval = try await approval { request in
            request.url?.path == "/v1/agent/device/approve" ? .init(statusCode: 502, data: Data()) : nil
        }
        await vmAtApproval.allowAgent()
        guard case .agentApproval = vmAtApproval.state else { return XCTFail("state is \(vmAtApproval.state)") }
        XCTAssertEqual(vmAtApproval.error, .unexpectedStatus(status: 502, code: nil))
    }

    func testAProjectWithAgentsOffSaysSo() async throws {
        try await seed()
        URLProtocolStub.reset { _ in
            .init(statusCode: 404, data: Data("404 page not found\n".utf8), headers: ["Content-Type": "text/plain"])
        }
        let vm = makeViewModel(mode: .connectAgent, agentCode: "BCDFGHJK")
        await vm.continueWithAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
        XCTAssertEqual(vm.error, .agentsUnavailable)
    }

    func testASessionWithoutTheAuthenticatorCodeCannotAllow() async throws {
        let vm = try await approval { request in
            guard request.url?.path == "/v1/agent/device/approve" else { return nil }
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if sent?["allow"] as? Bool == true {
                return self.problem(403, "E_AUTH_AGENT_SECOND_FACTOR_NEEDED")
            }
            return .init(statusCode: 200, data: Data(#"{"status":"denied"}"#.utf8))
        }
        await vm.allowAgent()
        guard case .agentApproval(let approval) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(approval.blocked, .secondFactorNeeded)

        // Allow is no longer sent; Deny still works.
        let before = URLProtocolStub.recordedRequests().count
        await vm.allowAgent()
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, before)
        await vm.denyAgent()
        XCTAssertEqual(vm.state, .agentDone(.denied))
    }

    func testTermsNotAgreedShowsTheTermsThenReturnsToTheApproval() async throws {
        let allows = CallCounter()
        let agreed = Flag()
        let vm = try await approval { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/agent/device/approve"):
                _ = allows.next()
                if !agreed.isSet { return self.problem(403, "E_AUTH_AGENT_TERMS_NOT_AGREED") }
                return .init(statusCode: 200, data: Data(#"{"status":"approved"}"#.utf8))
            case ("GET", "/v1/terms"):
                return .init(statusCode: 200, data: Data("""
                    {"required":true,"terms_version":"2027-01-15","terms_url":"https://example.com/terms"}
                    """.utf8))
            case ("POST", "/v1/terms"):
                agreed.set()
                return .init(statusCode: 200, data: Data(#"{"required":false,"terms_version":"2027-01-15"}"#.utf8))
            default:
                return nil
            }
        }
        await vm.allowAgent()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(prompt.terms.version, "2027-01-15")
        XCTAssertFalse(prompt.newAccount)
        XCTAssertTrue(vm.termsAreForAgent)

        // Leaving goes back to the approval and signs nobody out.
        vm.leaveTerms()
        guard case .agentApproval = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(vm.termsAreForAgent)

        await vm.allowAgent()
        guard case .terms = vm.state else { return XCTFail("state is \(vm.state)") }
        vm.setTermsTicked(true)
        await vm.agreeToTerms()

        // Agreed: the approval again. Agreeing to the terms allowed nothing.
        guard case .agentApproval = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(body(of: "/v1/terms", method: "POST")?["version"] as? String, "2027-01-15")
        XCTAssertNil(request(to: "/v1/sessions/terms"))
        XCTAssertEqual(allows.next(), 3, "Allow was sent twice so far, both times by the person")
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .agentDone(.connected(name: "Claude")))
    }

    func testASessionThatEndedMeanwhileSignsInAgain() async throws {
        let vm = try await approval { request in
            switch request.url?.path {
            case "/v1/agent/device/approve": return self.problem(401, "E_UNAUTHORIZED")
            case "/v1/sessions/refresh": return self.problem(401, "E_AUTH_SESSION_REVOKED")
            default: return nil
            }
        }
        await vm.allowAgent()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertTrue(vm.signingInForAgent)
        XCTAssertEqual(vm.agentCode.letters, "BCDFGHJK")
    }

    // MARK: - Nothing prints the code

    func testNothingPrintsTheAgentsCode() async throws {
        let vm = try await approval()
        let code = AgentUserCode("bcdf-ghjk")
        let things: [Any] = [
            code, vm.agentCode, vm.state, AuthScreenViewModel.State.agentCode,
            AuthScreenViewModel.State.agentDone(.expired), Optional(code) as Any, [code],
        ]
        for thing in things {
            var dumped = ""
            dump(thing, to: &dumped)
            for text in ["\(thing)", String(describing: thing), String(reflecting: thing), dumped] {
                for secret in ["BCDFGHJK", "BCDF-GHJK", "BCDF", "GHJK"] {
                    XCTAssertFalse(text.contains(secret), text)
                }
            }
        }
        XCTAssertTrue("\(code)".contains("redacted"))
        XCTAssertEqual(vm.agentCode.letters, "BCDFGHJK", "the view model does hold it")
    }

    // MARK: - The client's calls

    func testTheClientsAgentCalls() async throws {
        try await seed()
        let grant = UUID()
        URLProtocolStub.reset { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/agent/grants"):
                return .init(statusCode: 200, data: Data("""
                    {"grants":[{"id":"\(grant.uuidString.lowercased())","name":"Claude","agent_id":"claude-desktop",
                      "agent_version":"1.2","granted_at":"2026-12-23T10:00:00.5Z",
                      "tools":[{"pattern":"gkit.dives.read","label":"Read your dives and plans"},{"pattern":"gkit.plans.write"}]}]}
                    """.utf8))
            case ("DELETE", "/v1/agent/grants/\(grant.uuidString.lowercased())"):
                return .init(statusCode: 200, data: Data("""
                    {"id":"\(grant.uuidString.lowercased())","revoked_at":"2026-12-23T11:00:00Z","sessions_revoked":1}
                    """.utf8))
            case ("DELETE", _):
                return self.problem(404, "E_AUTH_AGENT_GRANT_NOT_FOUND")
            default:
                return self.agentRoutes(request)
            }
        }
        let client = makeClient()

        let view = try await client.lookUpAgentRequest(userCode: " bcdf-ghjk ")
        XCTAssertEqual(view.name, "Claude")
        XCTAssertEqual(view.expiresIn, 472)
        XCTAssertEqual(body(of: "/v1/agent/device/request")?["user_code"] as? String, "BCDFGHJK")
        let answer = try await client.answerAgentRequest(userCode: "BCDFGHJK", allow: false)
        XCTAssertEqual(answer.status, "denied")

        let agents = try await client.connectedAgents()
        XCTAssertEqual(agents.map(\.id), [grant.uuidString.lowercased()])
        XCTAssertEqual(agents[0].name, "Claude")
        XCTAssertEqual(agents[0].tools.map(\.pattern), ["gkit.dives.read", "gkit.plans.write"])
        XCTAssertEqual(ConnectedAgentsViewModel.summary(of: agents[0]), "Read your dives and plans · gkit.plans.write")
        let listed = try XCTUnwrap(request(to: "/v1/agent/grants"))
        XCTAssertEqual(listed.httpMethod, "GET")
        XCTAssertEqual(listed.value(forHTTPHeaderField: "Authorization"), "Bearer a")

        let removed = try await client.removeConnectedAgent(id: grant.uuidString)
        XCTAssertEqual(removed.sessionsRevoked, 1)
        do {
            try await client.removeConnectedAgent(id: UUID().uuidString)
            XCTFail("expected not found")
        } catch AuthError.agentGrantNotFound {}

        // What is no code, or no id, is refused before it is sent.
        let before = URLProtocolStub.recordedRequests().count
        do {
            _ = try await client.lookUpAgentRequest(userCode: "BCDF")
            XCTFail("expected an invalid code")
        } catch AuthError.agentUserCodeInvalid {}
        do {
            try await client.removeConnectedAgent(id: "../principal")
            XCTFail("expected not found")
        } catch AuthError.agentGrantNotFound {}
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, before)
    }

    func testTheClientsAgentCallsNeedASession() async {
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        do {
            _ = try await makeClient().connectedAgents()
            XCTFail("expected no session")
        } catch AuthError.noSession {
        } catch { XCTFail("\(error)") }
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
    }

    func testTheAgentCodesOfTheAPIMapToTheirErrors() {
        for (code, want) in [
            ("E_AUTH_AGENT_USER_CODE_INVALID", AuthError.agentUserCodeInvalid),
            ("E_AUTH_AGENT_SECOND_FACTOR_NEEDED", .agentSecondFactorNeeded),
            ("E_AUTH_AGENT_TERMS_NOT_AGREED", .agentTermsNotAgreed),
            ("E_AUTH_AGENT_DELEGATION_REQUIRES_HUMAN", .agentDelegationRequiresHuman),
            ("E_AUTH_AGENT_GRANT_NOT_FOUND", .agentGrantNotFound),
        ] {
            XCTAssertEqual(AuthErrorMapper.map(status: 403, code: code), want)
            XCTAssertNotEqual(want.errorDescription, AuthScreenStrings.errorUnexpected, code)
        }
    }

    func testTheConnectedAgentsListLoadsAndRemoves() async throws {
        try await seed()
        let grant = UUID().uuidString.lowercased()
        URLProtocolStub.reset { request in
            if request.httpMethod == "DELETE" {
                return .init(statusCode: 200, data: Data(
                    #"{"id":"\#(grant)","revoked_at":"2026-12-23T11:00:00Z","sessions_revoked":1}"#.utf8))
            }
            return .init(statusCode: 200, data: Data("""
                {"grants":[{"id":"\(grant)","agent_id":"claude-desktop","agent_version":"1.2",
                  "granted_at":"2026-12-23T10:00:00Z","tools":[]}]}
                """.utf8))
        }
        let list = ConnectedAgentsViewModel(auth: makeClient())
        XCTAssertNil(list.agents)
        await list.load()
        XCTAssertEqual(list.agents?.map(\.id), [grant])
        XCTAssertEqual(list.agents.map { ConnectedAgentsViewModel.title(of: $0[0]) }, "claude-desktop")
        await list.remove(id: grant)
        XCTAssertEqual(list.agents?.count, 0)
        XCTAssertNil(list.error)
        XCTAssertEqual(request(to: "/v1/agent/grants/\(grant)")?.httpMethod, "DELETE")

        // Agents off: the list draws nothing.
        URLProtocolStub.reset { _ in .init(statusCode: 404, data: Data(), headers: [:]) }
        let off = ConnectedAgentsViewModel(auth: makeClient())
        await off.load()
        XCTAssertTrue(off.unavailable)
    }

    // MARK: - What the approval says

    func testTheApprovalsWords() {
        let now = Date()
        XCTAssertEqual(AgentApprovalView.asked(now.addingTimeInterval(-20), now: now), "just now")
        XCTAssertEqual(AgentApprovalView.asked(now.addingTimeInterval(60), now: now), "just now")
        XCTAssertEqual(AgentApprovalView.asked(now.addingTimeInterval(-70), now: now), "a minute ago")
        XCTAssertEqual(AgentApprovalView.asked(now.addingTimeInterval(-130), now: now), "2 minutes ago")
        XCTAssertEqual(
            String(format: AuthScreenStrings.agentAccessTitleNamed, "Claude", "DiveLab"),
            "\u{201C}Claude\u{201D} would like to access your DiveLab account")
        XCTAssertEqual(AgentCodeView.shown("https://divelab.app/auth.md"), "divelab.app/auth.md")
        XCTAssertEqual(AuthScreenStrings.connectAgentButton, "Connect an AI agent")
        XCTAssertEqual(AuthScreenStrings.rowAgentAccessibility, "Connect an AI agent", "one wording for the button")
        XCTAssertEqual(AuthScreenStrings.agentTitle, "Connect an agent", "and one for the step's title")
    }

    // MARK: - Helpers

    private var keychain: KeychainStorage {
        KeychainStorage(service: keychainService, accessGroup: nil)
    }

    private func makeClient() -> AuthClient {
        let cfg = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        return AuthClient(
            config: cfg, urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            keychain: keychain, clock: { Date() })
    }

    // seed stores a signed-in person's session.
    private func seed() async throws {
        try await TokenStore(keychain: keychain).save(TokenSnapshot(
            accessToken: "a", accessExpiresAt: Date().addingTimeInterval(900),
            refreshToken: "r", principalID: principalID, scopes: ["user"]))
    }

    private func makeViewModel(
        client: AuthClient? = nil,
        mode: AuthScreenMode = .signIn,
        offered: Bool = true,
        agentCode: String? = nil,
        clock: TestClock? = nil,
        onComplete: @escaping (Session) -> Void = { _ in },
        onCancel: (() -> Void)? = nil
    ) -> AuthScreenViewModel {
        let vm = AuthScreenViewModel(
            auth: client ?? makeClient(), mode: mode, methods: [.apple, .magicLink], google: nil,
            uptime: { (clock?.now() ?? Date()).timeIntervalSinceReferenceDate },
            agentCode: agentCode, onComplete: onComplete, onCancel: onCancel)
        vm.setAgentForTesting(
            offered: offered, docURL: "https://auth.test/auth.md", code: agentCode ?? "")
        return vm
    }

    // approval is a view model on the approval for "Claude", for a
    // signed-in person; `first` answers a request before the usual
    // answers do.
    private func approval(
        clock: TestClock? = nil,
        first: (@Sendable (URLRequest) -> URLProtocolStub.StubbedResponse?)? = nil
    ) async throws -> AuthScreenViewModel {
        try await seed()
        URLProtocolStub.reset { request in first?(request) ?? self.agentRoutes(request) }
        let client = makeClient()
        try await client.restoreSession()
        let vm = makeViewModel(client: client, mode: .connectAgent, agentCode: "BCDFGHJK", clock: clock)
        await vm.continueWithAgentCode()
        guard case .agentApproval = vm.state else {
            XCTFail("not on the approval: \(vm.state)")
            return vm
        }
        return vm
    }

    private func serve() {
        URLProtocolStub.reset { self.agentRoutes($0) }
    }

    // agentRoutes answers as a project that connects agents does.
    private nonisolated func agentRoutes(_ request: URLRequest) -> URLProtocolStub.StubbedResponse {
        switch request.url?.path {
        case "/v1/agent/device/request":
            return .init(statusCode: 200, data: Data("""
                {"name":"Claude","agent_id":"claude-desktop","agent_version":"1.2",
                 "tools":[{"pattern":"gkit.dives.read","label":"Read your dives and plans"},{"pattern":"gkit.plans.write"}],
                 "requested_at":"2026-12-23T10:00:00Z","requested_ip":"203.0.113.9","expires_in":472}
                """.utf8))
        case "/v1/agent/device/approve":
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            let allow = sent?["allow"] as? Bool ?? false
            return .init(statusCode: 200, data: Data(#"{"status":"\#(allow ? "approved" : "denied")"}"#.utf8))
        case "/v1/factors":
            return .init(statusCode: 200, data: Data("""
                {"methods":[{"kind":"apple","factor_id":"9b2c6f3e-1d7a-4c55-9a0e-2f1c3b4d5e6f"},
                            {"kind":"email","email":"pat@example.com","verified":true}]}
                """.utf8))
        default:
            return .init(statusCode: 500, data: Data())
        }
    }

    private nonisolated func sessionOK() -> Data {
        Data(#"{"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principalID.uuidString)"}"#.utf8)
    }

    private nonisolated func problem(_ status: Int, _ code: String) -> URLProtocolStub.StubbedResponse {
        .init(statusCode: status, data: problemJSON(code: code),
              headers: ["Content-Type": "application/problem+json"])
    }

    private nonisolated func termsRequired() -> URLProtocolStub.StubbedResponse {
        .init(statusCode: 401, data: Data("""
            {"code":"E_AUTH_TERMS_REQUIRED","title":"t","detail":"d",
             "data":{"terms_ticket":"ticket-1","terms_version":"2026-12-23","terms_url":"https://example.com/terms",
                     "new_account":true,"expires_in":900}}
            """.utf8), headers: ["Content-Type": "application/problem+json"])
    }

    private func request(to path: String, method: String? = nil) -> URLRequest? {
        URLProtocolStub.recordedRequests().first {
            $0.url?.path == path && (method == nil || $0.httpMethod == method)
        }
    }

    private func body(of path: String, method: String? = nil) -> [String: Any]? {
        guard let data = request(to: path, method: method)?.httpBody else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// CallCounter counts calls from a stub, which runs off the main actor.
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    var count: Int { lock.withLock { value } }
}

// Flag is set from a stub, which runs off the main actor.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
