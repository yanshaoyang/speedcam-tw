import AppIntents

// Siri 語音指令：「嘿 Siri，測速提醒誤叫」等。也會出現在「捷徑」App，可做成自動化（連上車子藍牙就開始）。

struct ReportWrongIntent: AppIntent {
    static let title: LocalizedStringResource = "回報誤叫"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let msg = AppModel.shared.driver.report(.wrong)
        return .result(dialog: "\(msg)")
    }
}

struct ReportMissedIntent: AppIntent {
    static let title: LocalizedStringResource = "新增照相機"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let msg = AppModel.shared.driver.addCameraHere()
        return .result(dialog: "\(msg)")
    }
}

struct ReportNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "測速記錄"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "要記錄什麼")
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let msg = AppModel.shared.driver.report(.note, note: text)
        return .result(dialog: "\(msg)")
    }
}

struct StartDrivingIntent: AppIntent {
    static let title: LocalizedStringResource = "開始測速提醒"
    static let openAppWhenRun = true   // 定位只能在 App 打開時開始，之後可以鎖螢幕

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.driver.start()
        return .result()
    }
}

struct StopDrivingIntent: AppIntent {
    static let title: LocalizedStringResource = "停止測速提醒"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.driver.stop()
        return .result()
    }
}

struct SpeedCamShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReportWrongIntent(), phrases: [
            "\(.applicationName)誤叫", "\(.applicationName) 誤叫", "\(.applicationName)誤報",
        ])
        AppShortcut(intent: ReportMissedIntent(), phrases: [
            "\(.applicationName)照相機", "\(.applicationName) 照相機", "\(.applicationName)有照相機",
            "\(.applicationName)漏叫", "\(.applicationName) 漏叫", "\(.applicationName)漏報",
        ])
        AppShortcut(intent: ReportNoteIntent(), phrases: [
            "\(.applicationName)記錄", "\(.applicationName) 記錄",
        ])
        AppShortcut(intent: StartDrivingIntent(), phrases: [
            "\(.applicationName)開始", "開始\(.applicationName)",
        ])
        AppShortcut(intent: StopDrivingIntent(), phrases: [
            "\(.applicationName)停止", "停止\(.applicationName)",
        ])
    }
}
