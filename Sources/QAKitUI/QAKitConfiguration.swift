#if DEBUG
import QAKitCore
import SwiftUI
import UIKit

public struct QAKitConfiguration {
    public var notesResourceName: String
    public var seenDefaultsKey: String
    public var positionDefaultsKey: String
    public var defaultsPrefix: String
    public var accentColor: Color
    public var onOpenLink: (@MainActor (URL) -> Bool)?
    public var bottomBars: (@MainActor (UIView) -> [UIView])?
    public var keyboardAccessoryBars: (@MainActor (UIView) -> [UIView])?
    public var voiceRecorder: (any QAKitVoiceRecorder)?
    public var audioHooks: QAKitAudioHooks
    public var onHaptic: (@MainActor (QAKitHaptic) -> Void)?

    public init(
        notesResourceName: String = "QANotes",
        seenDefaultsKey: String = "qakit.notes.seenQA",
        positionDefaultsKey: String = "qakit.bar.position",
        defaultsPrefix: String = "qakit.markup",
        accentColor: Color = .accentColor,
        onOpenLink: (@MainActor (URL) -> Bool)? = nil,
        bottomBars: (@MainActor (UIView) -> [UIView])? = nil,
        keyboardAccessoryBars: (@MainActor (UIView) -> [UIView])? = nil,
        voiceRecorder: (any QAKitVoiceRecorder)? = nil,
        audioHooks: QAKitAudioHooks = .none,
        onHaptic: (@MainActor (QAKitHaptic) -> Void)? = nil
    ) {
        self.notesResourceName = notesResourceName
        self.seenDefaultsKey = seenDefaultsKey
        self.positionDefaultsKey = positionDefaultsKey
        self.defaultsPrefix = defaultsPrefix
        self.accentColor = accentColor
        self.onOpenLink = onOpenLink
        self.bottomBars = bottomBars
        self.keyboardAccessoryBars = keyboardAccessoryBars
        self.voiceRecorder = voiceRecorder
        self.audioHooks = audioHooks
        self.onHaptic = onHaptic
    }
}
#endif
