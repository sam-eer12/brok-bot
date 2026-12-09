import BrokCore
import SwiftUI

public struct AgentsAndTeamsView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  @State private var showNewAgentSheet = false
  @State private var newName = ""
  @State private var newPersona = ""
  @State private var newEngine: AgentEngineKind = .brokNativeBYOK
  @State private var newAutonomy: AutonomyMode = .smartTrust

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text("Agents & Teams")
              .font(.title2.bold())
              .foregroundStyle(palette.inkPrimary)
            Text("Brok coordinates your personal workspace alongside custom specialist agents and teams.")
              .font(.callout)
              .foregroundStyle(palette.inkSecondary)
          }
          Spacer()
          Button("New Agent") { showNewAgentSheet = true }
            .buttonStyle(.borderedProminent)
        }

        ForEach(state.workspace.agents) { agent in
          HStack(spacing: 14) {
            BrokStageView(state: .idle, tint: agent.isPrimary ? .sky : .violet, size: 36)
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(agent.name)
                  .font(.headline)
                  .foregroundStyle(palette.inkPrimary)
                if agent.isPrimary {
                  Text("Primary")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.accent.opacity(0.2))
                    .clipShape(Capsule())
                }
              }
              Text(agent.persona)
                .font(.callout)
                .foregroundStyle(palette.inkSecondary)
              Text("Engine: \(agent.engine.rawValue) · Autonomy: \(agent.autonomyMode.rawValue)")
                .font(.caption)
                .foregroundStyle(palette.inkSecondary)
            }
            Spacer()
            Button("Chat") {
              state.selectedAgentID = agent.id
              state.selectedEngine = agent.engine
              state.selectedSection = .chat
            }
          }
          .padding(14)
          .background(palette.card)
          .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.border, lineWidth: 1))
          .clipShape(RoundedRectangle(cornerRadius: 10))
        }
      }
      .padding(20)
    }
    .sheet(isPresented: $showNewAgentSheet) {
      VStack(alignment: .leading, spacing: 14) {
        Text("Create Custom Agent").font(.headline)
        TextField("Agent Name", text: $newName)
        TextField("Persona / Role", text: $newPersona)
        Picker("Engine", selection: $newEngine) {
          Text("Brok Native (BYOK)").tag(AgentEngineKind.brokNativeBYOK)
          Text("OpenCode (ACP)").tag(AgentEngineKind.openCodeACP)
          Text("Antigravity (agy ACP)").tag(AgentEngineKind.antigravityACP)
        }
        Picker("Autonomy Dial", selection: $newAutonomy) {
          Text("Smart Trust (Recommended)").tag(AutonomyMode.smartTrust)
          Text("Allow All").tag(AutonomyMode.allowAll)
          Text("Ask Every Step").tag(AutonomyMode.askEveryStep)
        }
        HStack {
          Spacer()
          Button("Cancel") { showNewAgentSheet = false }
          Button("Create") {
            let profile = AgentProfile(
              id: "agent-\(UUID().uuidString.prefix(8))",
              name: newName.isEmpty ? "Specialist" : newName,
              persona: newPersona.isEmpty ? "Focused assistant" : newPersona,
              systemInstructions: newPersona,
              engine: newEngine,
              autonomyMode: newAutonomy
            )
            showNewAgentSheet = false
            newName = ""
            newPersona = ""
            Task { await state.createAgent(profile) }
          }
          .buttonStyle(.borderedProminent)
        }
      }
      .padding(20)
      .frame(width: 400)
    }
  }
}

public struct SwarmBoardView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  @State private var teamID = "default"
  @State private var postBody = ""

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Swarm Board")
            .font(.title2.bold())
            .foregroundStyle(palette.inkPrimary)
          Text("Active agent slots: \(state.workspace.activeTurnIDs.count) / 3 · Inter-agent @mentions & handoffs")
            .font(.caption)
            .foregroundStyle(palette.inkSecondary)
        }
        Spacer()
      }
      .padding(16)
      .background(palette.sidebar)

      Divider().overlay(palette.border)

      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          if state.swarmMessages.isEmpty {
            Text("No swarm board updates yet. Post a brief or @mention a teammate below.")
              .font(.callout)
              .foregroundStyle(palette.inkSecondary)
              .padding(.top, 40)
          }
          ForEach(state.swarmMessages) { msg in
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(msg.fromAgentID)
                  .font(.subheadline.bold())
                  .foregroundStyle(palette.accent)
                Text(msg.kind.rawValue)
                  .font(.caption2)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(palette.elevatedCard)
                  .clipShape(Capsule())
                Spacer()
                if !msg.mentions.isEmpty {
                  Text(msg.mentions.map { "@\($0)" }.joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(palette.inkSecondary)
                }
              }
              Text(msg.body)
                .foregroundStyle(palette.inkPrimary)
            }
            .padding(12)
            .background(palette.card)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
          }
        }
        .padding(16)
      }

      Divider().overlay(palette.border)

      HStack(spacing: 10) {
        TextField("Post a swarm brief or @mention an agent…", text: $postBody)
          .textFieldStyle(.roundedBorder)
          .onSubmit { sendPost() }
        Button("Post") { sendPost() }
          .buttonStyle(.borderedProminent)
          .disabled(postBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .padding(12)
      .background(palette.sidebar)
    }
  }

  private func sendPost() {
    let text = postBody.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    postBody = ""
    Task { await state.postSwarmMessage(teamID: teamID, body: text) }
  }
}
