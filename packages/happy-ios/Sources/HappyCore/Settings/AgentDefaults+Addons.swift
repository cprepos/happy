import Foundation

/// Our addons' harnesses in the agent defaults: the desktop app and OpenCode,
/// Claude's "Manual" row and Codex's own default model. AgentDefaults.swift
/// keeps one `// addons` line per spot that calls in here, so upstream
/// merges do not conflict there.
extension AgentDefaults.Agent {
    /// The name of one of our addons' harnesses.
    var addonsName: String {
        switch self {
        case .claudeDesktop: ClaudeDesktopHarness.name
        case .opencode: OpencodeHarness.name
        default: ""
        }
    }

    /// The desktop app has nothing to configure: the desktop app owns it.
    var isAddonsUnconfigurable: Bool {
        self == .claudeDesktop
    }
}

extension AgentDefaults {
    /// "Manual", as Claude's own UI calls its `default` mode. It read
    /// "Default" before, which made it unfindable -- someone after the mode
    /// that asks about every tool call does not read "Default" as that
    /// mode. The other agents keep "Default", where it really is their own
    /// launch preset (agy especially).
    static let addonsClaudeManualName = "Manual"

    /// Codex's code default is `default`: it sends no model, so Codex runs
    /// its own default for the account. A named model fails on every account
    /// that does not offer it. Its catalog lists that row first
    /// (modelModeOptions.ts getCodexModelModes).
    static let addonsCodexDefaultModel = Option("default", "Default model")

    static func addonsCodeDefaults(_ agent: Agent) -> Config {
        switch agent {
        case .claudeDesktop: ClaudeDesktopHarness.defaults
        default: OpencodeHarness.defaults
        }
    }

    /// Our changes to upstream's code defaults, before the CLI version
    /// adjusts them.
    static func addonsAdjustCodeDefaults(_ config: inout Config, _ agent: Agent) {
        if agent == .codex {
            config.modelMode = addonsCodexDefaultModel.key
        }
    }

    /// OpenCode's stored permission mode, mapped onto its own catalog.
    static func addonsOverridePermissionMode(_ agent: Agent, _ value: String) -> String? {
        agent == .opencode ? OpencodeModes.normalize(value) : nil
    }

    static func addonsPermissionModes(_ agent: Agent) -> [Option] {
        agent == .opencode ? OpencodeModes.hardcodedOptions() : []
    }

    static func addonsHardcodedModels(_ agent: Agent) -> [Option] {
        agent == .opencode ? [Option("default", "Default model")] : []
    }

    /// A lone `default` row is dropped (no choice to make); beside real
    /// models (Codex) it stays.
    static func addonsDroppingLoneDefault(_ models: [Option]) -> [Option] {
        models.count > 1 ? models : models.filter { $0.key != "default" }
    }
}
