import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

// ConnectedAgentsViewModel holds the signed-in person's connected
// agents for ConnectedAgentsList, or for an app's own list.
@MainActor
public final class ConnectedAgentsViewModel: ObservableObject {
    // agents is nil until the first answer.
    @Published public private(set) var agents: [ConnectedAgent]?
    @Published public private(set) var error: AuthError?
    // removing is the id of the agent being removed.
    @Published public private(set) var removing: String?
    // unavailable: the project does not connect agents, or nobody is
    // signed in. The list then draws nothing.
    @Published public private(set) var unavailable = false

    private let client: AuthClient

    public init(auth: AuthClient) {
        self.client = auth
    }

    public func load() async {
        do {
            agents = try await client.connectedAgents()
            unavailable = false
            error = nil
        } catch AuthError.agentsUnavailable, AuthError.noSession {
            agents = []
            unavailable = true
        } catch let err as AuthError {
            error = err
        } catch {
            self.error = .network(code: -1)
        }
    }

    // remove disconnects one agent; its token stops working at once.
    // One the server no longer knows is gone from the list all the same.
    public func remove(id: String) async {
        guard removing == nil else { return }
        removing = id
        defer { removing = nil }
        do {
            try await client.removeConnectedAgent(id: id)
            agents?.removeAll { $0.id == id }
            error = nil
        } catch AuthError.agentGrantNotFound {
            agents?.removeAll { $0.id == id }
        } catch let err as AuthError {
            error = err
        } catch {
            self.error = .network(code: -1)
        }
    }

    // summary is one line of what an agent can do: the project's words
    // for each tool, or the tool's name.
    public static func summary(of agent: ConnectedAgent) -> String {
        agent.tools.map { tool in
            if let label = tool.label, !label.isEmpty { return label }
            return tool.pattern
        }.joined(separator: " · ")
    }

    // title is what the agent calls itself, or its id when it gave no
    // name.
    public static func title(of agent: ConnectedAgent) -> String {
        if let name = agent.name, !name.isEmpty { return name }
        return agent.agentId.isEmpty ? AuthScreenStrings.agentsUnnamed : agent.agentId
    }
}

#if canImport(SwiftUI)

// ConnectedAgentsList lists the signed-in person's connected agents
// in the sign-in window's look, each with what it can do, when it was connected
// and "Remove", which asks first. It draws nothing in a project that
// does not connect agents. For an account screen:
//
//     ConnectedAgentsList(auth: auth, theme: theme)
public struct ConnectedAgentsList: View {
    @StateObject private var viewModel: ConnectedAgentsViewModel
    private let theme: AuthScreenTheme
    @State private var asking: ConnectedAgent?
    @Environment(\.colorScheme) private var scheme

    public init(auth: AuthClient, theme: AuthScreenTheme = .default) {
        _viewModel = StateObject(wrappedValue: ConnectedAgentsViewModel(auth: auth))
        self.theme = theme
    }

    internal init(viewModel: ConnectedAgentsViewModel, theme: AuthScreenTheme = .default) {
        _viewModel = StateObject(wrappedValue: viewModel)
        self.theme = theme
    }

    public var body: some View {
        Group {
            if !viewModel.unavailable {
                ConnectedAgentsRows(viewModel: viewModel, asking: $asking)
            }
        }
        .environment(\.authScreenTheme, theme)
        .environment(\.colorScheme, theme.resolved(scheme))
        .task { await viewModel.load() }
        .confirmationDialog(
            String(format: AuthScreenStrings.agentsRemoveTitle,
                   asking.map(ConnectedAgentsViewModel.title(of:)) ?? ""),
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
            titleVisibility: .visible,
            presenting: asking
        ) { agent in
            Button(AuthScreenStrings.methodsRemove, role: .destructive) {
                Task { await viewModel.remove(id: agent.id) }
            }
            Button(AuthScreenStrings.cancel, role: .cancel) {}
        } message: { _ in
            Text(AuthScreenStrings.agentsRemoveMessage)
        }
    }
}

// The rows, apart from the list so they read the theme the list sets.
private struct ConnectedAgentsRows: View {
    @ObservedObject var viewModel: ConnectedAgentsViewModel
    @Binding var asking: ConnectedAgent?
    private var style = WindowStyle()

    init(viewModel: ConnectedAgentsViewModel, asking: Binding<ConnectedAgent?>) {
        self.viewModel = viewModel
        self._asking = asking
    }

    private var line: some View {
        Rectangle().fill(style.palette.hairline).frame(height: 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(AuthScreenStrings.agentsHeader)
                .font(style.font(20, .semibold, title: true))
                .foregroundStyle(style.palette.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)
            if let agents = viewModel.agents {
                if agents.isEmpty {
                    Text(AuthScreenStrings.agentsNone)
                        .font(style.font(15))
                        .foregroundStyle(style.palette.muted)
                        .frame(maxWidth: .infinity, minHeight: WindowStyle.minTap, alignment: .leading)
                }
                ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { line }
                    row(agent)
                }
            } else if viewModel.error == nil {
                WindowSpinner(color: style.palette.muted)
                    .padding(.vertical, 14)
            }
            if let message = viewModel.error?.errorDescription {
                ErrorLine(message)
                    .padding(.top, 12)
            }
        }
        .accessibilityIdentifier("auth.agents")
    }

    private func row(_ agent: ConnectedAgent) -> some View {
        let title = ConnectedAgentsViewModel.title(of: agent)
        let summary = ConnectedAgentsViewModel.summary(of: agent)
        return HStack(alignment: .center, spacing: 12) {
            HeadIconView(.glyph(.agent), size: 42)
            VStack(alignment: .leading, spacing: 2) {
                // In quotes: the name is the agent's own word.
                Text("\u{201C}" + title + "\u{201D}")
                    .font(style.font(15, .medium))
                    .foregroundStyle(style.palette.ink)
                if !summary.isEmpty {
                    Text(summary)
                        .font(style.font(13))
                        .foregroundStyle(style.palette.muted)
                }
                Text(String(
                    format: AuthScreenStrings.agentsConnectedOn,
                    agent.grantedAt.formatted(date: .abbreviated, time: .omitted)))
                    .font(style.font(13))
                    .foregroundStyle(style.palette.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if viewModel.removing == agent.id {
                WindowSpinner(color: style.palette.muted)
            } else {
                TextLink(AuthScreenStrings.methodsRemove, identifier: "auth.agents.remove") {
                    asking = agent
                }
                .disabled(viewModel.removing != nil)
                .accessibilityLabel(String(format: AuthScreenStrings.agentsRemoveTitle, title))
            }
        }
        .padding(.vertical, 12)
    }
}

#endif
