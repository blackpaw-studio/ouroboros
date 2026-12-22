// SPDX-License-Identifier: Apache-2.0
/// Who asked for a full-screen launch. Only the user's own makes an open preview give way: the agent's app checks and
/// tests run during its turn, which ends in a refresh of that preview.
public enum LaunchInitiator: Equatable, Sendable { case user, agent }
