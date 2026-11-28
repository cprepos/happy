extension TranslationCatalog {
    /// Upstream's `nativeSources` with our plugins' words added; upstream's
    /// words win where a key is in both. The catalog cache in
    /// TranslationCatalog.swift reads this in place of `nativeSources`, so
    /// upstream's list in NativeTranslations.swift carries no entry of ours.
    static let nativeSourcesWithPlugins: [String: [String: String]] = nativeSources.merging(pluginSources) { kept, added in
        kept.merging(added) { first, _ in first }
    }

    /// Words our plugins add to the app's own words, kept out of
    /// NativeTranslations.swift so upstream merges don't conflict there:
    /// the browser's (`browserSources`), the hardware keyboard's
    /// (`hardwareKeyboardSources`) and the rest below. Joined to
    /// `nativeSources` in `nativeSourcesWithPlugins`.
    static let pluginSources: [String: [String: String]] = [browserSources, hardwareKeyboardSources].reduce(pluginOwnSources) { all, area in
        all.merging(area) { kept, added in kept.merging(added) { first, _ in first } }
    }

    /// The resume row's note for an offline computer, and the chat's
    /// load-earlier-history button.
    static let pluginOwnSources: [String: [String: String]] = [
        "en": [
            "native.sessionResume.machineOffline": "This session's computer is offline. Resume appears here once the computer is on and Happy CLI is running on it.",
            "native.chat.loadPreviousHistory": "Load previous history",
        ],
        "ru": [
            "native.sessionResume.machineOffline": "Компьютер этой сессии не в сети. Кнопка возобновления появится здесь, когда компьютер будет включён и на нём будет запущен Happy CLI.",
            "native.chat.loadPreviousHistory": "Загрузить предыдущую историю",
        ],
        "pl": [
            "native.sessionResume.machineOffline": "Komputer tej sesji jest offline. Wznowienie pojawi się tutaj, gdy komputer będzie włączony i będzie na nim działać Happy CLI.",
            "native.chat.loadPreviousHistory": "Wczytaj wcześniejszą historię",
        ],
        "es": [
            "native.sessionResume.machineOffline": "El ordenador de esta sesión está sin conexión. Reanudar aparecerá aquí cuando el ordenador esté encendido y Happy CLI se esté ejecutando en él.",
            "native.chat.loadPreviousHistory": "Cargar historial anterior",
        ],
        "it": [
            "native.sessionResume.machineOffline": "Il computer di questa sessione è offline. Riprendi comparirà qui quando il computer sarà acceso e Happy CLI sarà in esecuzione.",
            "native.chat.loadPreviousHistory": "Carica la cronologia precedente",
        ],
        "pt": [
            "native.sessionResume.machineOffline": "O computador desta sessão está offline. Retomar aparecerá aqui quando o computador estiver ligado e o Happy CLI estiver em execução nele.",
            "native.chat.loadPreviousHistory": "Carregar histórico anterior",
        ],
        "ca": [
            "native.sessionResume.machineOffline": "L'ordinador d'aquesta sessió està fora de línia. Reprèn apareixerà aquí quan l'ordinador estigui engegat i Happy CLI s'hi estigui executant.",
            "native.chat.loadPreviousHistory": "Carrega l'historial anterior",
        ],
        "zh-Hans": [
            "native.sessionResume.machineOffline": "此会话所在的电脑已离线。电脑开机并运行 Happy CLI 后，恢复选项会显示在这里。",
            "native.chat.loadPreviousHistory": "加载更早的历史记录",
        ],
        "zh-Hant": [
            "native.sessionResume.machineOffline": "此工作階段所在的電腦已離線。電腦開機並執行 Happy CLI 後，繼續選項會顯示在這裡。",
            "native.chat.loadPreviousHistory": "載入更早的歷史記錄",
        ],
        "ja": [
            "native.sessionResume.machineOffline": "このセッションのコンピューターはオフラインです。コンピューターの電源が入り Happy CLI が実行されると、ここに再開が表示されます。",
            "native.chat.loadPreviousHistory": "以前の履歴を読み込む",
        ],
    ]
}
