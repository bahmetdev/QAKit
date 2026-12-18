#if DEBUG
import QAKitCore
import SwiftUI
import UIKit

public struct QAKitAppearance {
    public var accent: Color
    public var fillAccent: Color
    public var screenBackground: Color
    public var cardBackground: Color
    public var cardOutline: Color
    public var primaryInk: Color
    public var secondaryInk: Color
    public var sectionTitleInk: Color
    public var chipBackground: Color
    public var chipForeground: Color
    public var cardCornerRadius: CGFloat

    public init(
        accent: Color = .accentColor,
        fillAccent: Color? = nil,
        screenBackground: Color = Color(uiColor: .systemGroupedBackground),
        cardBackground: Color = Color(uiColor: .secondarySystemGroupedBackground),
        cardOutline: Color = Color.primary.opacity(0.06),
        primaryInk: Color = .primary,
        secondaryInk: Color = .secondary,
        sectionTitleInk: Color? = nil,
        chipBackground: Color? = nil,
        chipForeground: Color? = nil,
        cardCornerRadius: CGFloat = 24
    ) {
        self.accent = accent
        self.fillAccent = fillAccent ?? accent
        self.screenBackground = screenBackground
        self.cardBackground = cardBackground
        self.cardOutline = cardOutline
        self.primaryInk = primaryInk
        self.secondaryInk = secondaryInk
        self.sectionTitleInk = sectionTitleInk ?? secondaryInk
        self.chipBackground = chipBackground ?? accent.opacity(0.13)
        self.chipForeground = chipForeground ?? accent
        self.cardCornerRadius = cardCornerRadius
    }

    public func contrastGlyphInk(in environment: EnvironmentValues) -> Color {
        let resolved = UIColor(cgColor: fillAccent.resolve(in: environment).cgColor)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return .white }
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return luminance > 0.5 ? .black : .white
    }
}

public struct QAKitConfiguration {
    public var notesResourceName: String
    public var seenDefaultsKey: String
    public var positionDefaultsKey: String
    public var defaultsPrefix: String
    public var accentColor: Color
    public var appearance: QAKitAppearance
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
        appearance: QAKitAppearance? = nil,
        onOpenLink: (@MainActor (URL) -> Bool)? = nil,
        bottomBars: (@MainActor (UIView) -> [UIView])? = nil,
        keyboardAccessoryBars: (@MainActor (UIView) -> [UIView])? = nil,
        voiceRecorder: (any QAKitVoiceRecorder)? = nil,
        audioHooks: QAKitAudioHooks = .none,
        onHaptic: (@MainActor (QAKitHaptic) -> Void)? = nil
    ) {
        let resolvedAppearance = appearance ?? QAKitAppearance(accent: accentColor)
        self.notesResourceName = notesResourceName
        self.seenDefaultsKey = seenDefaultsKey
        self.positionDefaultsKey = positionDefaultsKey
        self.defaultsPrefix = defaultsPrefix
        self.accentColor = resolvedAppearance.accent
        self.appearance = resolvedAppearance
        self.onOpenLink = onOpenLink
        self.bottomBars = bottomBars
        self.keyboardAccessoryBars = keyboardAccessoryBars
        self.voiceRecorder = voiceRecorder
        self.audioHooks = audioHooks
        self.onHaptic = onHaptic
    }
}
#endif
