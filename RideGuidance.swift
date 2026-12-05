import ActivityKit
import AVFoundation
import Foundation
import SwiftUI

@MainActor
final class RideGuidance: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private let speech = AVSpeechSynthesizer()
    private var activity: Activity<RideActivityAttributes>?
    private var activityUpdate: Task<Void, Never>?
    private var lastState: RideActivityAttributes.ContentState?
    private var muted = false

    override init() {
        super.init()
        speech.usesApplicationAudioSession = true
        speech.delegate = self
    }

    func start(muted: Bool, instruction: String) {
        setMuted(muted)
        let state = RideActivityAttributes.ContentState(instruction: instruction, distance: nil, symbol: "location.north.line")
        let older = Activity<RideActivityAttributes>.activities
        for item in older {
            Task { await item.end(nil, dismissalPolicy: .immediate) }
        }
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            activity = try? Activity.request(attributes: RideActivityAttributes(),
                                             content: ActivityContent(state: state, staleDate: nil),
                                             pushType: nil)
            lastState = state
        }
        speak(instruction)
    }

    func publish(instruction: String, distance: String?, symbol: String = "location.north.line") {
        guard let activity else { return }
        let state = RideActivityAttributes.ContentState(instruction: instruction, distance: distance, symbol: symbol)
        guard lastState != state else { return }
        lastState = state
        let previous = activityUpdate
        activityUpdate = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    func finish(arrived: Bool = false) {
        speech.stopSpeaking(at: .immediate)
        releaseAudio()
        if arrived { speak("You’ve arrived.") }

        if let activity {
            self.activity = nil
            lastState = nil
            let lastUpdate = activityUpdate
            activityUpdate = nil
            lastUpdate?.cancel()
            Task {
                await lastUpdate?.value
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        if muted {
            speech.stopSpeaking(at: .immediate)
            releaseAudio()
        }
    }

    func speak(_ text: String) {
        guard !muted, !text.isEmpty else { return }
        speech.stopSpeaking(at: .immediate)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .voicePrompt,
                                    options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try session.setActive(true)
        } catch {
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speech.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.releaseAudioWhenIdle() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.releaseAudioWhenIdle() }
    }

    private func releaseAudioWhenIdle() {
        if !speech.isSpeaking { releaseAudio() }
    }

    private func releaseAudio() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
