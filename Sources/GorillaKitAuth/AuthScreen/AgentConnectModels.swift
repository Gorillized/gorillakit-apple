import Foundation

// What the sign-in window holds while a person connects an AI agent
// with the code the agent shows them (docs/product/auth.md, "Connecting
// an agent").

// AgentUserCode is the code a person types: eight letters, shown as
// XXXX-XXXX. It is read whatever its case, spaces and dashes, as the
// server reads it.
public struct AgentUserCode: Equatable, Sendable {
    public static let length = 8

    // letters are the code's letters as typed so far: upper case,
    // eight at most, nothing else.
    public let letters: String

    // init reads whatever was typed or pasted: "bcdf ghjk", "BCDF-GHJK"
    // and " bcdfghjk " are one code. Only letters count.
    public init(_ typed: String = "") {
        letters = String(typed.uppercased().filter { $0.isLetter }.prefix(AgentUserCode.length))
    }

    // formatted is the code as the field shows it. The dash appears
    // with the fifth letter, so deleting back over it works.
    public var formatted: String {
        guard letters.count > 4 else { return letters }
        return letters.prefix(4) + "-" + letters.dropFirst(4)
    }

    public var isComplete: Bool { letters.count == AgentUserCode.length }
    public var isEmpty: Bool { letters.isEmpty }
}

// The code lets whoever is signed in connect the agent that shows it,
// so printing it, or anything that holds it, shows no letters.
extension AgentUserCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "AgentUserCode(\(letters.count) of \(AgentUserCode.length) letters, redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["count": letters.count]) }
}

// AgentTool is one thing the agent asks to do: the project's sentence
// for it ("Read your dives and plans") when it has one, else only the
// tool's name or pattern.
public struct AgentTool: Equatable, Sendable {
    public let pattern: String
    public let label: String?
    // required: the agent cannot work without it. The person cannot
    // turn it off; they allow it with the rest or deny everything.
    public let required: Bool

    public init(pattern: String, label: String? = nil, required: Bool = false) {
        self.pattern = pattern
        self.label = label.flatMap { $0.isEmpty ? nil : $0 }
        self.required = required
    }

    // title is what the window calls it: the label, else the pattern.
    public var title: String { label ?? pattern }
}

// AgentApproval is the step that asks "Connect “name”?": what the
// agent says of itself and what it asks for. Every word of name,
// agentID and agentVersion is the agent's own claim.
public struct AgentApproval: Equatable, Sendable {
    public enum Blocked: Equatable, Sendable {
        // secondFactorNeeded: the account has an authenticator and the
        // session was opened without its code. Allow is not offered.
        case secondFactorNeeded
    }

    public let name: String
    public let agentID: String
    public let agentVersion: String
    public let tools: [AgentTool]
    public let requestedAt: Date
    // requestedIP is the address the agent asked from, when known.
    public let requestedIP: String?
    // account is the signed-in person's email, when the account has
    // one and it could be read.
    public var account: String?
    public var blocked: Blocked?
    // choosable: the person may turn permissions off. False when the
    // window could not read which ones the agent needs, or when auth
    // refused the choice twice: then it is all of them or none.
    public var choosable: Bool = true
    // changed: what the agent asks for was looked up again after auth
    // refused the answer, and the ticks were drawn anew; the step says
    // so.
    public var changed: Bool = false
    // declined are the patterns the person turned off. Every
    // permission starts on; a required one cannot be turned off.
    public private(set) var declined: Set<String> = []

    // granted are the tools still on: what Allow gives the agent.
    public var granted: [AgentTool] { tools.filter { !declined.contains($0.pattern) } }

    // isOn: the tool is still ticked.
    public func isOn(_ tool: AgentTool) -> Bool { !declined.contains(tool.pattern) }

    // canTurnOff: the tool's tick answers a tap.
    public func canTurnOff(_ tool: AgentTool) -> Bool { choosable && !tool.required }

    // setTool turns one of the request's tools on or off. A required
    // tool, a pattern the agent did not ask for, or a request whose
    // permissions cannot be chosen, changes nothing.
    public mutating func setTool(_ pattern: String, on: Bool) {
        guard choosable, let tool = tools.first(where: { $0.pattern == pattern }), !tool.required else { return }
        if on {
            declined.remove(pattern)
        } else {
            declined.insert(pattern)
        }
    }

    // keeping carries the person's choices over to the same request
    // looked up again: what they turned off stays off where it is
    // still asked for and may still be turned off.
    internal func keeping(_ earlier: AgentApproval) -> AgentApproval {
        var out = self
        out.blocked = earlier.blocked
        for pattern in earlier.declined {
            out.setTool(pattern, on: false)
        }
        return out
    }

    public init(
        name: String, agentID: String, agentVersion: String, tools: [AgentTool],
        requestedAt: Date, requestedIP: String? = nil, account: String? = nil, blocked: Blocked? = nil
    ) {
        self.name = name
        self.agentID = agentID
        self.agentVersion = agentVersion
        self.tools = tools
        self.requestedAt = requestedAt
        self.requestedIP = requestedIP.flatMap { $0.isEmpty ? nil : $0 }
        self.account = account
        self.blocked = blocked
    }

    // required nil: which tools are required could not be read, so
    // none may be turned off.
    internal init(_ view: DeviceRequestView, required: Set<String>? = [], account: String?) {
        self.init(
            name: view.name, agentID: view.agentId, agentVersion: view.agentVersion,
            tools: view.tools.map {
                AgentTool(pattern: $0.pattern, label: $0.label, required: required?.contains($0.pattern) ?? false)
            },
            requestedAt: view.requestedAt, requestedIP: view.requestedIp, account: account)
        self.choosable = required != nil
    }
}

// AgentConnectOutcome is how connecting an agent ended.
public enum AgentConnectOutcome: Equatable, Sendable {
    // connected: the person allowed it. name is what the agent calls
    // itself.
    case connected(name: String)
    case denied
    // expired: the code was used, answered or older than ten minutes
    // by the time the person answered.
    case expired
}
