import AppKit
import DeckCore

@MainActor extension WorkspaceModel {
    func preview(_ tile: UUID, shows id: UUID?) {
        guard visibleTiles[tile] != id else { return }
        visibleTiles[tile] = id
        updateRenderingRates()
    }

    func updateRenderingRates() {
        let windowVisible = viewerWindow.map {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) && !NSApp.isHidden
        } ?? false
        let mode = viewMode
        let selectedID = mode == .overview ? nil : focused?.id
        let overview = mode == .overview && !showsAllTerminals
        let allVisible = overview && (workspace.gridMode ?? 0) == 0
        let tiles = Set(visibleTiles.values)
        let previews = Set(visible.filter {
            $0.profile.hasVNC && !$0.previewsTerminal && $0.worker != nil && $0.id != selectedID &&
            (allVisible || tiles.contains($0.id))
        }.map(\.id))
        for s in sessions where s.worker != nil {
            let policy = StreamPolicy.resolve(windowVisible: windowVisible, active: NSApp.isActive,
                focused: mode.showsDesktop && s.id == selectedID, previewVisible: previews.contains(s.id),
                overview: overview, count: previews.count)
            s.schedule(policy)
        }
    }
}

@MainActor extension DesktopSession {
    var renderingInfo: [String: Any] {
        guard active else { return [:] }
        return ["mode": streamPolicy.mode.rawValue, "fpsLimit": streamPolicy.fps, "fps": displayFPS]
    }

    var streamHint: String? {
        guard active else { return nil }
        return "\(streamPolicy.mode.rawValue) · \(displayFPS.formatted(.number.precision(.fractionLength(0...1)))) FPS · limit \(streamPolicy.fps.formatted())"
    }

    func schedule(_ policy: StreamPolicy) {
        requestedPolicy = policy
        if policy.mode == .focus { captureTask?.cancel(); captureTask = nil }
        guard captureTask == nil else { return }
        if policy == streamPolicy {
            downgrade?.cancel(); downgrade = nil
        } else if streamPolicy.mode == .focus && policy.fps < streamPolicy.fps {
            guard downgrade == nil else { return }
            downgrade = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self else { return }
                downgrade = nil
                applyPolicy(requestedPolicy)
            }
        } else {
            applyPolicy(policy)
        }
    }

    func applyPolicy(_ next: StreamPolicy, initial: Bool = false) {
        let old = streamPolicy
        guard initial || old != next else { return }
        streamPolicy = next
        worker?.setFPS(next.fps)
        if initial || old.jpeg != next.jpeg { quality() }
        lastFrameTime = .distantPast
        qualityChanged = Date()
        if next.mode == .hidden || next.mode == .background { frame?.textures.discard() }
        if !initial && active && next.jpeg == nil && (old.jpeg != nil || next.mode == .capture) {
            requestSharpFrame()
        }
    }

    func resetStream() {
        downgrade?.cancel(); downgrade = nil
        captureTask?.cancel(); captureTask = nil
        refreshID = 0
        refreshStarted = .distantPast
        displayFPS = 0
        framesSinceSample = 0
        sampleStart = ProcessInfo.processInfo.systemUptime
        streamPolicy = .hidden
        frame?.textures.discard()
    }

    func requestSharpFrame() {
        refreshID += 1
        refreshStarted = Date()
        worker?.enqueue(.refresh(refreshID))
    }

    // A short, per-session boost never changes the workspace or keyboard focus.
    func boostForMCP() {
        guard active, streamPolicy.mode != .focus else { return }
        downgrade?.cancel(); downgrade = nil
        captureTask?.cancel()
        applyPolicy(.capture)
        captureTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self else { return }
            captureTask = nil
            applyPolicy(requestedPolicy)
        }
    }

    func prepareCapture() async throws {
        guard active else { throw DeckError("Connect before capturing the desktop") }
        let revision = connectionRevision
        boostForMCP()
        if frame?.refresh != refreshID && Date().timeIntervalSince(refreshStarted) >= 2 {
            requestSharpFrame()
        }
        let target = refreshID
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while (frame?.refresh ?? 0) < target {
            guard active, connectionRevision == revision else { throw DeckError("Connection changed during capture") }
            guard ContinuousClock.now < deadline else { throw DeckError("Fresh VNC frame timed out. Retry capture.") }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard active, connectionRevision == revision else { throw DeckError("Connection changed during capture") }
    }
}
