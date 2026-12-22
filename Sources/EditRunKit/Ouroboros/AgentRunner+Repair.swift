// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

extension AgentRunner {
    /// The one repair of an Ouroboros edit whose new version failed. A fresh conversation: the agent sees the request, what
    /// went wrong and the files as they are. `progress` is the edit's first run's, so both runs together stay within the
    /// limits of one request.
    /// `broughtIn` is what the first run brought in from outside, for the reply to name; without it, what its log shows.
    public func repair(request: String, after loss: SwapCover.Loss, crash: GuestCrashSummary?, progress: Progress,
                       broughtIn: OutsideContent? = nil) async {
        let text = OuroborosPrompt.repair(request: request, after: loss, crash: crash, files: projectFileNames(),
                                          broughtIn: broughtIn ?? OutsideContent(log: progress.log))
        await run(resuming: [AgentMessage(role: .user, content: [.text(text)])], progress: progress.forRepair, prompt: request)
    }
}

private extension AgentRunner.Progress {
    /// Everything spent so far counts. What the first run built doesn't: that is what failed.
    var forRepair: Self {
        var progress = self
        progress.lastBuildSucceeded = false
        progress.dirty = false
        progress.changedProject = false
        progress.lastRun = nil
        return progress
    }
}
