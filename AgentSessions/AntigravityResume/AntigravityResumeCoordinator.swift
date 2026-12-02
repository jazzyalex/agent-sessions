import Foundation

@MainActor
final class AntigravityResumeCoordinator {
    private let env: AntigravityCLIEnvironment
    private let builder: AntigravityResumeCommandBuilder
    private let launcher: AntigravityTerminalLaunching

    init(env: AntigravityCLIEnvironment,
         builder: AntigravityResumeCommandBuilder,
         launcher: AntigravityTerminalLaunching) {
        self.env = env
        self.builder = builder
        self.launcher = launcher
    }

    func resumeInTerminal(input: AntigravityResumeInput,
                          dryRun: Bool = false) async -> AntigravityResumeResult {
        guard let id = input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else {
            return AntigravityResumeResult(launched: false, strategy: .none,
                                          error: String(localized: "The Antigravity conversation ID is unavailable."),
                                          command: nil)
        }

        // Probing spawns a login shell plus per-candidate --help with no
        // timeout, so it must never run on the MainActor.
        let env = self.env
        let binaryOverride = input.binaryOverride
        let probe = await Task.detached { env.probe(customPath: binaryOverride) }.value
        guard case let .success(info) = probe else {
            let message: String
            switch probe {
            case .failure(.notFound):
                message = "Antigravity CLI executable not found."
            case .failure(.invalidResponse):
                message = "Failed to execute agy --version."
            case .success:
                message = "Antigravity CLI not found." // unreachable; guard ensures failure
            }
            return AntigravityResumeResult(launched: false, strategy: .none, error: message, command: nil)
        }

        guard info.supportsResume else {
            return AntigravityResumeResult(launched: false, strategy: .none,
                                          error: String(localized: "Installed Antigravity CLI does not support --conversation."),
                                          command: nil)
        }
        let strategy = AntigravityResumeCommandBuilder.Strategy.resumeByID(id: id)
        let resultStrategy = AntigravityStrategyUsed.resumeByID

        let pkg: AntigravityResumeCommandBuilder.CommandPackage
        do {
            pkg = try builder.makeCommand(strategy: strategy, binaryURL: info.binaryURL, workingDirectory: input.workingDirectory)
        } catch {
            return AntigravityResumeResult(launched: false, strategy: resultStrategy, error: error.localizedDescription, command: nil)
        }

        if dryRun {
            return AntigravityResumeResult(launched: false, strategy: resultStrategy, error: nil, command: pkg.shellCommand)
        }

        do {
            try await launcher.launchInTerminal(pkg)
            return AntigravityResumeResult(launched: true, strategy: resultStrategy, error: nil, command: pkg.shellCommand)
        } catch {
            return AntigravityResumeResult(launched: false, strategy: resultStrategy, error: error.localizedDescription, command: nil)
        }
    }
}
