import FluidAudio
import SwiftUI

/// Models, to Figma windows 24 and 24B: the engine that turns your voice into text,
/// grouped by capability on two tabs. One model is active at a time. Installed, active,
/// downloading and not yet downloaded all sit in the same column at the right, so a
/// progress line becomes a Use button in the same spot when it lands.
struct ModelsPage: View {
    @State private var settings = Settings.shared
    @State private var library = ModelLibrary.shared

    enum Tab: String { case english, multilingual }

    private var tab: Binding<Tab> {
        Binding(
            get: { Tab(rawValue: settings.openTabs["models"] ?? "") ?? .english },
            set: { settings.openTabs["models"] = $0.rawValue }
        )
    }

    private var models: [SpeechModelID] {
        SpeechModelID.allCases.filter { $0.isEnglishOnly == (tab.wrappedValue == .english) }
    }

    var body: some View {
        PageScroll {
            PageHeader(
                "Models",
                subtitle: "Pick how SigmaFlow hears you. Every model runs on this Mac, so nothing you say leaves it."
            )
            TabStrip(tabs: [(.english, "English only"), (.multilingual, "Multilingual")], selection: tab)
        } content: {
            Card {
                let rows = models
                ForEach(Array(rows.enumerated()), id: \.element) { index, model in
                    ModelRow(model: model, library: library, settings: settings)
                    if index < rows.count - 1 { CardDivider() }
                }
            }
        }
        .onAppear { library.refresh() }
    }
}

/// One model: name, blurb and three aligned facts at the left, the two gauges in the
/// middle, and the one action that fits its state in a fixed column at the right.
private struct ModelRow: View {
    let model: SpeechModelID
    let library: ModelLibrary
    let settings: Settings

    private var isActive: Bool { settings.activeModel == model }

    /// TinyASR's size is its language's: the pack the next dictation uses, as downloaded.
    private var sizeText: String {
        guard model == .tinyASR, let catalog = TinyASRCatalog.shared,
              let choice = TinyASRLanguage.choice(setting: settings.tinyASRLanguage, preferred: Locale.preferredLanguages, catalog: catalog),
              let pack = catalog.file(named: choice.pack) else { return model.sizeText }
        return TinyASRPacks.megabytes(pack.size)
    }

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.wide) {
            VStack(alignment: .leading, spacing: DS.Space.tight) {
                Text(model.displayName)
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.ink)
                Text(model.blurb)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: DS.Space.measureNarrow, alignment: .leading)
                // Three columns that line up across rows at the Figma width. The row is
                // built for 1160 and the window goes down to 980, where this column loses
                // about 180 points; the facts then stack rather than hold their line, because
                // a line that will not give way grows the page past the window and drags the
                // sidebar off its left edge.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        Text(model.languages)
                            .frame(width: DS.Material.factsLanguagesWidth, alignment: .leading)
                        Text(sizeText)
                            .frame(width: DS.Material.factsSizeWidth, alignment: .leading)
                        Text(model.deliveryText)
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: DS.Space.captionGap) {
                        Text(model.languages)
                        Text(sizeText)
                        Text(model.deliveryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.inkSecondary)
                switch model {
                case .tinyASR: TinyASRLanguageLine(library: library, settings: settings)
                case .cohere: CohereLanguageLine(settings: settings)
                default: EmptyView()
                }
                if case .failed(let message) = library.state(of: model) {
                    Text(message)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.ink)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: DS.Material.gaugeRowGap) {
                GaugeLine(label: "Accuracy", value: model.accuracy)
                GaugeLine(label: "Speed", value: model.speed)
            }

            HStack(spacing: DS.Space.tight) {
                Spacer(minLength: 0)
                action
            }
            .frame(width: DS.Material.actionSlotWidth, height: DS.Control.height)
        }
        .padding(.horizontal, DS.Space.rowPadX)
        .padding(.vertical, DS.Space.rowPadY)
    }

    @ViewBuilder
    private var action: some View {
        if isActive {
            TagChip(text: "Active")
        } else {
            switch library.state(of: model) {
            case .builtIn:
                useButton
            case .downloaded:
                AppButton(title: "", icon: "trash-can") { library.delete(model) }
                useButton
            case .downloading(let fraction):
                AppButton(title: "", icon: "close") { library.cancelDownload(model) }
                ProgressLine(fraction: fraction)
            case .notDownloaded:
                AppButton(title: "Download", kind: .secondary, icon: "download") { library.download(model) }
            case .failed:
                AppButton(title: "Try again", kind: .secondary, icon: "renew") { library.download(model) }
            }
        }
    }

    private var useButton: some View {
        AppButton(title: "Use", kind: .secondary, fixedWidth: DS.Material.useButtonWidth) {
            settings.activeModel = model
        }
    }
}

// MARK: - Language

/// TinyASR's Language line (Paper Explorations, "Models: choosing TinyASR's language", 1A):
/// the popup, and beside it what SigmaFlow listens for. A language not on this Mac yet puts
/// "Download 34 MB" beside the popup, then the progress line; the old language keeps working
/// until the new pack is here and checked (`ModelLibrary.tinyASRSwitch`).
private struct TinyASRLanguageLine: View {
    let library: ModelLibrary
    let settings: Settings

    /// The setting when it names a language TinyASR has; nil is Automatic.
    private func stored(_ catalog: TinyASRCatalog) -> String? {
        settings.tinyASRLanguage.flatMap { TinyASRLanguage.known($0, catalog: catalog) }
    }

    /// What the popup shows: the pick on its way, else the setting.
    private func shown(_ catalog: TinyASRCatalog) -> ModelLibrary.TinyASRSwitch.Target {
        if let pending = library.tinyASRSwitch { return pending.target }
        return stored(catalog).map { .language($0) } ?? .automatic
    }

    private func code(_ target: ModelLibrary.TinyASRSwitch.Target, _ catalog: TinyASRCatalog) -> String {
        switch target {
        case .automatic: TinyASRLanguage.automaticCode(catalog: catalog)
        case .language(let code): code
        }
    }

    private func face(_ target: ModelLibrary.TinyASRSwitch.Target, _ catalog: TinyASRCatalog) -> String {
        let name = TinyASRLanguage.name(of: code(target, catalog))
        return target == .automatic ? "Automatic (\(name))" : name
    }

    var body: some View {
        if let catalog = TinyASRCatalog.shared {
            let target = shown(catalog)
            let current = TinyASRLanguage.name(of: code(stored(catalog).map { .language($0) } ?? .automatic, catalog))
            let popup = MenuPopup(text: face(target, catalog)) { menu(catalog, chosen: target) }
            let note: String = if library.tinyASRSwitch != nil {
                "\(current) keeps working until \(TinyASRLanguage.name(of: code(target, catalog))) is here"
            } else {
                "SigmaFlow listens for \(current) only"
            }
            VStack(alignment: .leading, spacing: DS.Space.tight) {
                LanguageLine(popup: popup, extra: download(catalog), note: note)
                if case .failed(let message) = library.tinyASRSwitch?.phase {
                    Text(message)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.ink)
                }
            }
        }
    }

    /// Beside the popup while a pick waits for its pack: its size, then its progress.
    @ViewBuilder
    private func download(_ catalog: TinyASRCatalog) -> some View {
        if let pending = library.tinyASRSwitch {
            switch pending.phase {
            case .waiting:
                let bytes = library.tinyASRChoice(for: pending.target).map { TinyASRPacks.downloadBytes($0, catalog: catalog) } ?? 0
                AppButton(title: "Download \(TinyASRPacks.megabytes(bytes))", kind: .secondary, icon: "download") {
                    library.downloadTinyASRSwitch()
                }
            case .downloading(let fraction):
                HStack(spacing: DS.Space.tight) {
                    AppButton(title: "", icon: "close") { library.cancelTinyASRSwitch() }
                    ProgressLine(fraction: fraction)
                }
            case .failed:
                AppButton(title: "Try again", kind: .secondary, icon: "renew") { library.downloadTinyASRSwitch() }
            }
        }
    }

    /// Automatic first, then the languages on this Mac, then the rest with what each costs.
    private func menu(_ catalog: TinyASRCatalog, chosen: ModelLibrary.TinyASRSwitch.Target) -> [MenuPopup.Item] {
        var here: [MenuPopup.Item] = []
        var elsewhere: [MenuPopup.Item] = []
        for language in TinyASRLanguage.menuLanguages(catalog: catalog) {
            guard let choice = TinyASRLanguage.choice(code: language.code, catalog: catalog) else { continue }
            let target = ModelLibrary.TinyASRSwitch.Target.language(language.code)
            let isChosen = chosen == target
            if TinyASRPacks.isReady(choice, catalog: catalog) {
                here.append(.choice(language.name, isChosen: isChosen) { library.chooseTinyASR(target) })
            } else {
                let size = TinyASRPacks.megabytes(TinyASRPacks.downloadBytes(choice, catalog: catalog))
                elsewhere.append(.choice(language.name, badge: size, isChosen: isChosen) { library.chooseTinyASR(target) })
            }
        }
        let automatic = TinyASRLanguage.choice(code: TinyASRLanguage.automaticCode(catalog: catalog), catalog: catalog)
        let automaticSize = automatic.flatMap { choice in
            TinyASRPacks.isReady(choice, catalog: catalog)
                ? nil : TinyASRPacks.megabytes(TinyASRPacks.downloadBytes(choice, catalog: catalog))
        }
        var items: [MenuPopup.Item] = [
            .choice(face(.automatic, catalog), badge: automaticSize, isChosen: chosen == .automatic) {
                library.chooseTinyASR(.automatic)
            },
        ]
        if !here.isEmpty { items += [.separator, .heading("On this Mac")] + here }
        if !elsewhere.isEmpty { items += [.separator, .heading("Download")] + elsewhere }
        return items
    }
}

/// Cohere's Language line: the same popup, with nothing to download, since every language
/// comes in the one model. Automatic is the Mac's language, as before there was a popup.
private struct CohereLanguageLine: View {
    let settings: Settings

    private var stored: CohereAsrConfig.Language? {
        settings.cohereLanguage.flatMap { CohereAsrConfig.Language(rawValue: $0) }
    }

    private var automaticFace: String {
        "Automatic (\(CohereEngine.name(of: CohereEngine.language(preferred: Locale.preferredLanguages))))"
    }

    var body: some View {
        let languages = CohereAsrConfig.Language.allCases
            .map { ($0, CohereEngine.name(of: $0)) }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        let popup = MenuPopup(text: stored.map { CohereEngine.name(of: $0) } ?? automaticFace) {
            [MenuPopup.Item.choice(automaticFace, isChosen: stored == nil) { settings.cohereLanguage = nil }, .separator]
                + languages.map { language, name in
                    MenuPopup.Item.choice(name, isChosen: stored == language) { settings.cohereLanguage = language.rawValue }
                }
        }
        LanguageLine(popup: popup, extra: EmptyView(), note: "All \(languages.count) come with it")
    }
}

/// The popup, what sits beside it, and the note, on one line under the facts. Where that
/// doesn't fit the note drops under the popup, and at the window's narrowest the download
/// does too, rather than push the row wider.
private struct LanguageLine<Extra: View>: View {
    let popup: MenuPopup
    let extra: Extra
    let note: String

    private var noteText: some View {
        Text(note)
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.dim)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Material.languageLineGap) {
                popup
                extra
                noteText.fixedSize()
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: DS.Space.snug) {
                HStack(spacing: DS.Material.languageLineGap) {
                    popup
                    extra
                }
                .fixedSize()
                noteText.fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: DS.Space.snug) {
                popup
                extra
                noteText.fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, DS.Material.languageLineTop)
    }
}
