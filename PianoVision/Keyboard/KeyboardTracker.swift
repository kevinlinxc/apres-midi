import ARKit
import Foundation
import Observation
import QuartzCore
import simd

/// Owns the ARKit session: hand tracking (for calibration), world tracking (to persist the
/// keyboard's pose with a WorldAnchor), and the calibration state machine.
@MainActor
@Observable
final class KeyboardTracker {
    enum Calibration: Equatable {
        case idle
        /// Auto-detect: play single notes across the keyboard and we fit the keyboard line.
        /// Keeps listening until the player taps Done; the outlines follow the fit as they play.
        case auto(notes: Int, lowest: UInt8?, highest: UInt8?, hasFit: Bool)
        /// Manual: mark A0, then C8 (pinch with your index fingertip on the key, or just press it).
        case markLow
        case markHigh(low: SIMD3<Float>)
    }

    private enum Keys {
        static let anchorID = "Keyboard.anchorID"
        static let keyWidth = "Keyboard.whiteKeyWidth"
        static let offsetY = "Keyboard.offsetY"
        static let offsetZ = "Keyboard.offsetZ"
    }

    // MARK: Published state

    private(set) var calibration: Calibration = .idle
    private(set) var isCalibrated = false
    private(set) var status = "Open the immersive space to start tracking"
    private(set) var geometry = KeyboardGeometry()
    /// World transform of keyboard space (A0 key top centre), before fine-tune offsets.
    private(set) var baseTransform: simd_float4x4 = KeyboardTracker.defaultTransform
    /// Latest tracked fingertips, for drawing calibration cursors.
    private(set) var fingertips: [SIMD3<Float>] = []
    private(set) var capturedPoints: [SIMD3<Float>] = []

    /// Fine-tune nudges in metres (persisted).
    var offsetY: Float = Float(UserDefaults.standard.double(forKey: Keys.offsetY)) {
        didSet { UserDefaults.standard.set(Double(offsetY), forKey: Keys.offsetY) }
    }
    var offsetZ: Float = Float(UserDefaults.standard.double(forKey: Keys.offsetZ)) {
        didSet { UserDefaults.standard.set(Double(offsetZ), forKey: Keys.offsetZ) }
    }

    var keyboardTransform: simd_float4x4 {
        var offset = matrix_identity_float4x4
        offset.columns.3 = [0, offsetY, offsetZ, 1]
        return baseTransform * offset
    }

    var isCalibrating: Bool { calibration != .idle }

    /// Before calibration: float a keyboard-sized frame ~60 cm in front of where the app started.
    static let defaultTransform: simd_float4x4 = {
        var m = matrix_identity_float4x4
        m.columns.3 = [-0.6, 0.78, -0.55, 1]
        return m
    }()

    // MARK: ARKit

    // Data providers can only be run once, so a fresh set is made each time the space opens.
    @ObservationIgnored private var session = ARKitSession()
    @ObservationIgnored private var handTracking = HandTrackingProvider()
    @ObservationIgnored private var worldTracking = WorldTrackingProvider()
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var hands: [HandAnchor.Chirality: HandState] = [:]
    @ObservationIgnored private var autoCalibrator = AutoCalibrator()
    /// Placement from before calibration started, restored if it's cancelled.
    @ObservationIgnored private var placementBeforeCalibration: (transform: simd_float4x4, geometry: KeyboardGeometry, calibrated: Bool, status: String)?
    @ObservationIgnored private var savedAnchorID: UUID? = UserDefaults.standard.string(forKey: Keys.anchorID).flatMap { UUID(uuidString: $0) }

    private struct HandState {
        var tips: [HandSkeleton.JointName: SIMD3<Float>] = [:]
        var history: [(time: TimeInterval, tips: [HandSkeleton.JointName: SIMD3<Float>])] = []
        var isPinching = false
        var indexTip: SIMD3<Float>? { tips[.indexFingerTip] }
    }

    private static let tipJoints: [HandSkeleton.JointName] = [
        .thumbTip, .indexFingerTip, .middleFingerTip, .ringFingerTip, .littleFingerTip,
    ]

    init() {
        let width = Float(UserDefaults.standard.double(forKey: Keys.keyWidth))
        if width > 0.015, width < 0.03 { geometry.whiteKeyWidth = width }
    }

    func start() async {
        guard tasks.isEmpty else { return }
        session = ARKitSession()
        handTracking = HandTrackingProvider()
        worldTracking = WorldTrackingProvider()
        hands = [:]
        var providers: [any DataProvider] = []
        let auth = await session.requestAuthorization(for: [.handTracking, .worldSensing])
        let useHands = HandTrackingProvider.isSupported && auth[.handTracking] == .allowed
        let useWorld = WorldTrackingProvider.isSupported && auth[.worldSensing] == .allowed
        if useHands { providers.append(handTracking) }
        if useWorld { providers.append(worldTracking) }
        guard !providers.isEmpty else {
            status = "Hand/world tracking unavailable (Simulator or permission denied). Using a default keyboard position."
            return
        }
        do {
            try await session.run(providers)
        } catch {
            status = "ARKit failed to start: \(error.localizedDescription)"
            return
        }
        status = savedAnchorID == nil ? "Not calibrated yet" : "Looking for your saved keyboard position…"
        if useHands {
            tasks.append(Task { [weak self] in
                guard let updates = self?.handTracking.anchorUpdates else { return }
                for await update in updates { self?.process(hand: update.anchor) }
            })
        }
        if useWorld {
            tasks.append(Task { [weak self] in
                guard let updates = self?.worldTracking.anchorUpdates else { return }
                for await update in updates { self?.process(world: update.anchor, event: update.event) }
            })
        }
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        session.stop()
    }

    // MARK: Calibration API

    /// Moves the uncalibrated keyboard frame (used by the Simulator test launch).
    func placeUncalibrated(at position: SIMD3<Float>) {
        guard !isCalibrated else { return }
        baseTransform.columns.3 = SIMD4(position, 1)
    }

    /// Where the headset is right now, if world tracking is running.
    func deviceTransform() -> simd_float4x4? {
        guard worldTracking.state == .running,
              let anchor = worldTracking.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()),
              anchor.isTracked else { return nil }
        return anchor.originFromAnchorTransform
    }

    func beginAutoCalibration() {
        autoCalibrator = AutoCalibrator()
        capturedPoints = []
        placementBeforeCalibration = (baseTransform, geometry, isCalibrated, status)
        calibration = .auto(notes: 0, lowest: nil, highest: nil, hasFit: false)
    }

    func beginManualCalibration() {
        capturedPoints = []
        placementBeforeCalibration = nil
        calibration = .markLow
    }

    /// The player's stop button. Auto-detect keeps the fit from every note played; if there isn't
    /// a usable fit yet (or in manual marking), it stops and keeps the previous position.
    func stopCalibration() {
        guard case .auto = calibration else { return cancelCalibration() }
        if let result = autoCalibrator.fit() {
            finish(low: result.low, high: result.high)
            if calibration == .idle {
                status = String(format: "Auto-calibrated from %d notes (fit error %.1f mm)", result.notesUsed, result.rms * 1000)
                return
            }
        }
        cancelCalibration()
        status = "Stopped: not enough spread-out notes to place the keyboard, so the previous position was kept."
    }

    func cancelCalibration() {
        if case .auto = calibration, let before = placementBeforeCalibration {
            baseTransform = before.transform
            geometry = before.geometry
            isCalibrated = before.calibrated
            status = before.status
        }
        placementBeforeCalibration = nil
        calibration = .idle
        capturedPoints = []
    }

    func clearCalibration() {
        if let id = savedAnchorID {
            Task { try? await worldTracking.removeAnchor(forID: id) }
        }
        savedAnchorID = nil
        UserDefaults.standard.removeObject(forKey: Keys.anchorID)
        UserDefaults.standard.removeObject(forKey: Keys.keyWidth)
        geometry = KeyboardGeometry()
        baseTransform = Self.defaultTransform
        isCalibrated = false
        status = "Calibration cleared"
    }

    /// Called for every note-on. During calibration, the pressing fingertip marks the key.
    func noteOn(_ note: UInt8) {
        switch calibration {
        case .idle:
            return
        case .auto:
            guard let tip = pressingFingertip() else { return }
            capturedPoints.append(tip)
            autoCalibrator.add(note: note, fingertip: tip)
            let result = autoCalibrator.fit()
            // Preview the fit live so the outlines snap onto the keys as more notes come in.
            if let result, place(low: result.low, high: result.high) {
                status = String(format: "Fit error %.1f mm", result.rms * 1000)
                    + (result.notesSetAside > 0 ? " (\(result.notesSetAside) stray note\(result.notesSetAside == 1 ? "" : "s") left out)" : "")
            }
            calibration = .auto(notes: autoCalibrator.distinctNotes, lowest: autoCalibrator.lowestNote,
                                highest: autoCalibrator.highestNote, hasFit: result != nil)
        case .markLow:
            if note == KeyboardGeometry.lowestNote, let tip = pressingFingertip() { markLow(tip) }
        case let .markHigh(low):
            if note == KeyboardGeometry.highestNote, let tip = pressingFingertip() { finish(low: low, high: tip) }
        }
    }

    private func pinched(at point: SIMD3<Float>) {
        switch calibration {
        case .markLow: markLow(point)
        case let .markHigh(low): finish(low: low, high: point)
        default: break
        }
    }

    private func markLow(_ point: SIMD3<Float>) {
        capturedPoints = [point]
        calibration = .markHigh(low: point)
    }

    /// Moves the keyboard to span `low`...`high` without saving. False if that can't be an 88-key piano.
    @discardableResult
    private func place(low: SIMD3<Float>, high: SIMD3<Float>) -> Bool {
        var along = high - low
        along.y = 0
        let distance = simd_length(along)
        guard distance > 0.6, distance < 2.0 else {
            status = String(format: "Those points are %.0f cm apart, which doesn't look like an 88-key piano.", distance * 100)
            return false
        }
        let x = along / distance
        let y = SIMD3<Float>(0, 1, 0)
        let z = simd_cross(x, y)          // toward the player
        let origin = SIMD3<Float>(low.x, (low.y + high.y) / 2, low.z)
        baseTransform = simd_float4x4(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(origin, 1))
        geometry.whiteKeyWidth = distance / KeyboardGeometry.whiteKeySpan
        return true
    }

    private func finish(low: SIMD3<Float>, high: SIMD3<Float>) {
        guard place(low: low, high: high) else {
            // Auto-detect keeps listening so more notes can fix it; manual marking starts over.
            if case .auto = calibration { return }
            status += " Try again."
            calibration = .idle
            return
        }
        isCalibrated = true
        calibration = .idle
        placementBeforeCalibration = nil
        capturedPoints = []
        status = String(format: "Calibrated: key width %.1f mm", geometry.whiteKeyWidth * 1000)
        UserDefaults.standard.set(Double(geometry.whiteKeyWidth), forKey: Keys.keyWidth)
        Task { await persistAnchor(baseTransform) }
    }

    private func persistAnchor(_ transform: simd_float4x4) async {
        guard WorldTrackingProvider.isSupported else { return }
        if let old = savedAnchorID { try? await worldTracking.removeAnchor(forID: old) }
        let anchor = WorldAnchor(originFromAnchorTransform: transform)
        do {
            try await worldTracking.addAnchor(anchor)
            savedAnchorID = anchor.id
            UserDefaults.standard.set(anchor.id.uuidString, forKey: Keys.anchorID)
        } catch {
            status = "Calibrated, but couldn't save a world anchor: \(error.localizedDescription)"
        }
    }

    // MARK: Tracking updates

    private func process(world anchor: WorldAnchor, event: AnchorUpdate<WorldAnchor>.Event) {
        guard anchor.id == savedAnchorID, event != .removed, anchor.isTracked else { return }
        let firstFix = !isCalibrated
        baseTransform = anchor.originFromAnchorTransform
        isCalibrated = true
        if firstFix { status = "Restored saved keyboard position" }
    }

    private func process(hand anchor: HandAnchor) {
        guard anchor.isTracked, let skeleton = anchor.handSkeleton else {
            hands[anchor.chirality] = nil
            fingertips = hands.values.flatMap { $0.tips.values }
            return
        }
        var state = hands[anchor.chirality] ?? HandState()
        for name in Self.tipJoints {
            let joint = skeleton.joint(name)
            guard joint.isTracked else { state.tips[name] = nil; continue }
            let m = anchor.originFromAnchorTransform * joint.anchorFromJointTransform
            state.tips[name] = [m.columns.3.x, m.columns.3.y, m.columns.3.z]
        }
        let now = CACurrentMediaTime()
        state.history.append((now, state.tips))
        state.history.removeAll { now - $0.time > 0.3 }

        // Pinch detection with hysteresis.
        if let thumb = state.tips[.thumbTip], let index = state.indexTip {
            let gap = simd_distance(thumb, index)
            if !state.isPinching, gap < 0.012 {
                state.isPinching = true
                pinched(at: index)
            } else if state.isPinching, gap > 0.03 {
                state.isPinching = false
            }
        }
        hands[anchor.chirality] = state
        fingertips = hands.values.flatMap { $0.tips.values }
    }

    /// The fingertip that moved down the most in the last ~0.3 s: that's the one that pressed the key.
    private func pressingFingertip() -> SIMD3<Float>? {
        var best: (drop: Float, tip: SIMD3<Float>)?
        for state in hands.values {
            for (name, tip) in state.tips {
                let highest = state.history.compactMap { $0.tips[name]?.y }.max() ?? tip.y
                let drop = highest - tip.y
                if best == nil || drop > best!.drop { best = (drop, tip) }
            }
        }
        guard let best else { return nil }
        if best.drop > 0.004 { return best.tip }
        // Nothing clearly moved: fall back to the lowest fingertip.
        return hands.values.flatMap { $0.tips.values }.min { $0.y < $1.y }
    }
}
