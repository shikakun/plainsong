import AppKit

// 起動、入力、スクロール、ウィンドウの大きさの変更にかかる時間とCPU時間、メモリを、設定を変えながら計測
// 使い方: bench <Plainsong.app> [比較対象.app ...]

let emptyLaunchRuns = 20
let restoredLaunchRuns = 10
let sessionRuns = 5
let keystrokes = 300
let scrollEvents = 200
let scrollDelta: Int32 = 40
let resizeDelta: CGFloat = 120
let windowSize = CGSize(width: 800, height: 700)

struct Scenario {
    var name: String
    var settings: [String: String] = [:]
}

let scenarios = [
    Scenario(name: "横書き"),
    Scenario(name: "縦書き", settings: ["orientation": "vertical"]),
    Scenario(name: "縦書きの原稿用紙", settings: ["orientation": "vertical", "guide": "manuscriptPaper"]),
    Scenario(name: "横書きで表示を増やす", settings: [
        "guide": "ruledLines",
        "showsLineNumbers": "<true/>",
        "showsNewlines": "<true/>",
        "showsWhitespace": "<true/>",
        "enabledStatusBarItems": "(characterCount, wordCount, manuscriptPages)",
    ]),
]

/// コンテナに残っている設定に左右されないよう、組版に関わる設定をすべて起動引数で上書きする
let baseSettings: [String: String] = {
    let screen = NSScreen.screens.first?.frame ?? .zero
    let frame = [100, 100, windowSize.width, windowSize.height, screen.minX, screen.minY, screen.width, screen.height]
        .map { String(Int($0)) }.joined(separator: " ")
    return [
        "fontFamily": "sansSerif",
        "fontSize": "16",
        "lineSpacing": "standard",
        "orientation": "horizontal",
        "guide": "blank",
        "usesKerning": "<false/>",
        "usesReadableWidth": "<false/>",
        "highlightsMarkdown": "<true/>",
        "showsNewlines": "<false/>",
        "showsWhitespace": "<false/>",
        "showsLineNumbers": "<false/>",
        "addsParagraphSpacing": "<false/>",
        "indentsParagraphs": "<false/>",
        "hangsPunctuation": "<true/>",
        "theme": "standard",
        "enabledToolbarItems": "()",
        "enabledStatusBarItems": "()",
        "NSWindow Frame Editor": frame + " ",
        "ApplePersistenceIgnoreState": "<true/>",
    ]
}()

/// 見出し、会話、半角英数、Markdownの記法を含む、10万字ほどの文章
let restoredText: String = {
    var text = ""
    var section = 1
    while (text as NSString).length < 100_000 {
        text += """
        ## 第\(section)節

        朝の光がカーテンの隙間から差し込み、机の上の原稿用紙を白く照らしていた。書きかけの一行を読み返し、言葉をひとつ削っては、またひとつ足す。そうしているうちに、窓の外では鳥が鳴きはじめ、遠くの線路を始発の電車が通り過ぎていった。

        「もう少しだけ、書いてから寝るよ」と彼は言った。2026年12月4日、午前5時30分。机の端には、Plainsongで書いた3つの下書きと、読みかけの文庫本が積まれている。

        - **締め切り**は来週の金曜日
        - `draft.txt`を[サイト](https://example.com)に公開する
        - 第3章の構成を*見直す*

        > 言葉は、書いた瞬間よりも、読み返したときにその重さがわかる。

        昨日は確かだと思えた比喩が、今朝はひどく軽く見える。それでも消さずに残しておくのは、いつかその軽さが必要になる日が来るかもしれないからだ。書くことは、選ぶことであり、選ばなかったものを覚えておくことでもある。


        """
        section += 1
    }
    return text
}()

struct LaunchResult {
    var window: Double
    var settled: Double
    var cpu: Double
    var memory: Double
}

struct TypingResult {
    var key: Double
    var settle: Double
}

struct SessionResult {
    var end: TypingResult
    var start: TypingResult
    var scroll: Double
    var scrolled: Bool
    var resize: Double
    var resizeTime: Double
    var memory: Double
    var peakMemory: Double
    var missingCharacters: Double
}

let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
}()

func wallMs() -> Double {
    Date().timeIntervalSince1970 * 1000
}

func processStartMs(_ pid: pid_t) -> Double {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    sysctl(&mib, 4, &info, &size, nil, 0)
    let start = info.kp_proc.p_un.__p_starttime
    return Double(start.tv_sec) * 1000 + Double(start.tv_usec) / 1000
}

func resourceUsage(_ pid: pid_t) -> rusage_info_v4 {
    var info = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return info
}

func cpuMs(_ pid: pid_t) -> Double {
    let usage = resourceUsage(pid)
    return Double(usage.ri_user_time + usage.ri_system_time) * Double(timebase.numer) / Double(timebase.denom) / 1e6
}

func footprintMB(_ pid: pid_t) -> Double {
    Double(resourceUsage(pid).ri_phys_footprint) / 1_048_576
}

func peakFootprintMB(_ pid: pid_t) -> Double {
    Double(resourceUsage(pid).ri_lifetime_max_phys_footprint) / 1_048_576
}

func hasWindow(_ pid: pid_t) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.contains {
        ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
    }
}

/// 保存した内容が残っていると次の起動で復元されてしまうので、起動のたびに置き直す
/// 本番のPlainsongで書いた内容を消さないよう、bundle IDが.benchで終わるアプリのものだけを扱う
func savedDataDirectory(_ url: URL) -> URL? {
    guard let identifier = Bundle(url: url)?.bundleIdentifier, identifier.hasSuffix(".bench") else { return nil }
    return FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Containers/\(identifier)/Data/Library/Application Support/\(identifier)")
}

func resetSavedData(_ url: URL, text: String?) throws {
    guard let directory = savedDataDirectory(url) else { return }
    try? FileManager.default.removeItem(at: directory)
    if let text {
        let draft = directory.appending(path: "Drafts/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: draft.appending(path: "text.txt"))
    }
}

func launch(_ url: URL, scenario: Scenario, restoring text: String?) async throws -> NSRunningApplication {
    try resetSavedData(url, text: text)
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.arguments = baseSettings.merging(scenario.settings) { $1 }.flatMap { ["-\($0.key)", $0.value] }
    return try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
}

func waitForWindow(_ pid: pid_t, since start: Double) -> Bool {
    while !hasWindow(pid) {
        if wallMs() - start > 10000 {
            FileHandle.standardError.write(Data("ウィンドウが出ませんでした。画面がロックされていないか確かめてください\n".utf8))
            return false
        }
        usleep(250)
    }
    return true
}

func quit(_ pid: pid_t) {
    kill(pid, SIGKILL)
    usleep(400_000)
}

/// CPU時間が`quiet`のあいだ増えなくなるまで待ち、最後に動いていた時刻を返す
func waitUntilIdle(_ pid: pid_t, quiet: Double = 500, notBefore: Double = 0) -> Double {
    var last = cpuMs(pid)
    var lastChange = wallMs()
    let start = lastChange
    while wallMs() - lastChange < quiet || wallMs() < notBefore {
        if wallMs() - start > 60000 {
            FileHandle.standardError.write(Data("60秒たってもCPUの使用が止まりませんでした\n".utf8))
            break
        }
        usleep(20000)
        let current = cpuMs(pid)
        if current - last > 1 {
            last = current
            lastChange = wallMs()
        }
    }
    return lastChange
}

func axElement(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success, let value,
          CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeBitCast(value, to: AXUIElement.self)
}

func axValue<T: BitwiseCopyable>(_ element: AXUIElement, _ attribute: String, _ type: AXValueType, _ initial: T) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
          CFGetTypeID(value) == AXValueGetTypeID()
    else { return nil }
    var result = initial
    return AXValueGetValue(unsafeBitCast(value, to: AXValue.self), type, &result) ? result : nil
}

func setAXValue(_ element: AXUIElement, _ attribute: String, _ type: AXValueType, _ value: some BitwiseCopyable) {
    var value = value
    guard let axValue = AXValueCreate(type, &value) else { return }
    AXUIElementSetAttributeValue(element, attribute as CFString, axValue)
}

/// 入力がすべて届いたかを確かめるため、本文の文字数を読む
func characterCount(_ element: AXUIElement) -> Int {
    var count: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &count)
    return (count as? NSNumber)?.intValue ?? -1
}

func visibleLocation(_ element: AXUIElement) -> Int {
    axValue(element, kAXVisibleCharacterRangeAttribute, .cfRange, CFRange())?.location ?? -1
}

func moveCursor(_ element: AXUIElement, to location: Int) {
    setAXValue(element, kAXSelectedTextRangeAttribute, .cfRange, CFRange(location: location, length: 0))
}

func type(_ text: String, to pid: pid_t) {
    let characters = Array(text.utf16)
    for keyDown in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown) else { continue }
        event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
        event.postToPid(pid)
    }
}

/// 入力中の打鍵と、手を止めてから組み直しやジャーナルの書き出しが終わるまでを分けて計る
func typingCost(_ pid: pid_t) -> TypingResult {
    _ = waitUntilIdle(pid)
    let before = cpuMs(pid)
    for index in 0 ..< keystrokes {
        type(index % 40 == 39 ? "\n" : "あ", to: pid)
        usleep(8000)
    }
    let lastKey = wallMs()
    // 手を止めて0.5秒たつと組み直しが始まるので、それより短い間で打鍵の処理の終わりを見る
    _ = waitUntilIdle(pid, quiet: 200)
    let typed = cpuMs(pid)
    // ジャーナルは入力が2秒止まってから書き出す
    _ = waitUntilIdle(pid, notBefore: lastKey + 2500)
    return TypingResult(key: (typed - before) / Double(keystrokes), settle: cpuMs(pid) - typed)
}

func scrollCost(_ pid: pid_t, window: AXUIElement, text: AXUIElement, vertical: Bool) -> (Double, Bool) {
    let origin = axValue(window, kAXPositionAttribute, .cgPoint, CGPoint.zero) ?? .zero
    let size = axValue(window, kAXSizeAttribute, .cgSize, CGSize.zero) ?? .zero
    let center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
    // スクロールはプロセスに直接送っても届かないので、ポインタをウィンドウに置いてシステムに送る
    CGWarpMouseCursorPosition(center)
    _ = waitUntilIdle(pid)
    let visibleBefore = visibleLocation(text)
    let before = cpuMs(pid)
    for _ in 0 ..< scrollEvents {
        // 縦書きは右から左へ読み進めるので、横にスクロールする
        let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: vertical ? 0 : -scrollDelta,
            wheel2: vertical ? scrollDelta : 0,
            wheel3: 0
        )
        event?.location = center
        event?.post(tap: .cghidEventTap)
        usleep(16000)
    }
    _ = waitUntilIdle(pid)
    return ((cpuMs(pid) - before) / Double(scrollEvents), visibleLocation(text) > visibleBefore)
}

/// 縦書きでは高さが行の長さになるので、幅と高さの両方を変える
func resizeCost(_ pid: pid_t, window: AXUIElement) -> (Double, Double) {
    let size = axValue(window, kAXSizeAttribute, .cgSize, CGSize.zero) ?? .zero
    var cpu = 0.0
    var time = 0.0
    for target in [CGSize(width: size.width - resizeDelta, height: size.height - resizeDelta), size] {
        _ = waitUntilIdle(pid)
        let before = cpuMs(pid)
        let start = wallMs()
        setAXValue(window, kAXSizeAttribute, .cgSize, target)
        time += waitUntilIdle(pid) - start
        cpu += cpuMs(pid) - before
    }
    return (cpu / 2, time / 2)
}

func measureLaunch(_ url: URL, scenario: Scenario, restoring text: String?) async throws -> LaunchResult? {
    let start = wallMs()
    let pid = try await launch(url, scenario: scenario, restoring: text).processIdentifier
    let processStart = processStartMs(pid)
    defer { quit(pid) }
    guard waitForWindow(pid, since: start) else { return nil }
    let shown = wallMs()
    let settled = waitUntilIdle(pid)
    return LaunchResult(
        window: shown - processStart,
        settled: settled - processStart,
        cpu: cpuMs(pid),
        memory: footprintMB(pid)
    )
}

func measureSession(_ url: URL, scenario: Scenario) async throws -> SessionResult? {
    let app = try await launch(url, scenario: scenario, restoring: restoredText)
    let pid = app.processIdentifier
    defer { quit(pid) }
    guard waitForWindow(pid, since: wallMs()) else { return nil }
    app.activate()
    _ = waitUntilIdle(pid)
    let application = AXUIElementCreateApplication(pid)
    guard let text = axElement(application, kAXFocusedUIElementAttribute),
          let window = axElement(application, kAXFocusedWindowAttribute)
    else {
        FileHandle.standardError.write(Data("本文かウィンドウをアクセシビリティで読めませんでした\n".utf8))
        return nil
    }
    let length = characterCount(text)
    moveCursor(text, to: length)
    let end = typingCost(pid)
    moveCursor(text, to: 0)
    let start = typingCost(pid)
    let missing = length + keystrokes * 2 - characterCount(text)
    let vertical = scenario.settings["orientation"] == "vertical"
    let (scroll, scrolled) = scrollCost(pid, window: window, text: text, vertical: vertical)
    let (resize, resizeTime) = resizeCost(pid, window: window)
    // 大きさを変えた直後に一時的に増えるメモリは、CPUが止まってから少したって解放されるので、最大と分けて測る
    usleep(2_000_000)
    return SessionResult(
        end: end,
        start: start,
        scroll: scroll,
        scrolled: scrolled,
        resize: resize,
        resizeTime: resizeTime,
        memory: footprintMB(pid),
        peakMemory: peakFootprintMB(pid),
        missingCharacters: Double(missing)
    )
}

func measureEmptyTyping(_ url: URL) async throws -> TypingResult? {
    let app = try await launch(url, scenario: scenarios[0], restoring: nil)
    let pid = app.processIdentifier
    defer { quit(pid) }
    guard waitForWindow(pid, since: wallMs()) else { return nil }
    app.activate()
    return typingCost(pid)
}

func median(_ values: [Double], format: String = "%.2f") -> String {
    guard !values.isEmpty else { return "-" }
    return String(format: format, values.sorted()[values.count / 2])
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

let paths = Array(CommandLine.arguments.dropFirst())
guard !paths.isEmpty else {
    print("使い方: bench <Plainsong.app> [比べたい.app ...]")
    exit(64)
}

guard AXIsProcessTrusted() else {
    print("キー入力を送るため、このターミナルにアクセシビリティの権限を与えてください")
    exit(1)
}

let apps = paths.map { URL(fileURLWithPath: $0) }
guard apps.allSatisfy({ savedDataDirectory($0) != nil }) else {
    print("保存した内容を消しながら測るので、mise run macos:benchでビルドした、bundle IDが.benchで終わるアプリだけを渡してください")
    exit(64)
}

do {
    // 1回目はサンドボックスのコンテナ作成などを含むので捨てる
    for url in apps {
        _ = try await measureLaunch(url, scenario: scenarios[0], restoring: nil)
    }
    // 時間帯による偏りが出ないよう、アプリを交互に起動する
    log("空の下書きで起動")
    var emptyLaunches = Array(repeating: [LaunchResult](), count: apps.count)
    for _ in 0 ..< emptyLaunchRuns {
        for (index, url) in apps.enumerated() {
            if let result = try await measureLaunch(url, scenario: scenarios[0], restoring: nil) {
                emptyLaunches[index].append(result)
            }
        }
    }
    log("空の下書きで入力")
    var emptyTypings = Array(repeating: [TypingResult](), count: apps.count)
    for _ in 0 ..< sessionRuns {
        for (index, url) in apps.enumerated() {
            if let result = try await measureEmptyTyping(url) {
                emptyTypings[index].append(result)
            }
        }
    }
    var restoredLaunches = Array(
        repeating: Array(repeating: [LaunchResult](), count: scenarios.count),
        count: apps.count
    )
    var sessions = Array(repeating: Array(repeating: [SessionResult](), count: scenarios.count), count: apps.count)
    for (scenarioIndex, scenario) in scenarios.enumerated() {
        log("\(scenario.name): 10万字の下書きで起動")
        for _ in 0 ..< restoredLaunchRuns {
            for (index, url) in apps.enumerated() {
                if let result = try await measureLaunch(url, scenario: scenario, restoring: restoredText) {
                    restoredLaunches[index][scenarioIndex].append(result)
                }
            }
        }
        log("\(scenario.name): 入力、スクロール、大きさの変更")
        for _ in 0 ..< sessionRuns {
            for (index, url) in apps.enumerated() {
                if let result = try await measureSession(url, scenario: scenario) {
                    sessions[index][scenarioIndex].append(result)
                }
            }
        }
    }

    for (index, path) in paths.enumerated() {
        let launch = emptyLaunches[index]
        let typing = emptyTypings[index]
        print(path)
        print("  空の下書き")
        print("    起動（ms）                   ウィンドウまで \(median(launch.map(\.window)))")
        print("    起動直後のメモリ（MB）       \(median(launch.map(\.memory)))")
        print("    1打鍵のCPU（ms）             \(median(typing.map(\.key)))")
        for (scenarioIndex, scenario) in scenarios.enumerated() {
            let restored = restoredLaunches[index][scenarioIndex]
            let session = sessions[index][scenarioIndex]
            print("  10万字の下書き：\(scenario.name)")
            let window = median(restored.map(\.window))
            print("    起動（ms）                   ウィンドウまで \(window)  落ち着くまで \(median(restored.map(\.settled)))")
            print("    起動から落ち着くまでのCPU（ms） \(median(restored.map(\.cpu)))")
            print("    落ち着いたときのメモリ（MB） \(median(restored.map(\.memory)))")
            let (endKey, startKey) = (median(session.map(\.end.key)), median(session.map(\.start.key)))
            print("    1打鍵のCPU（ms）             末尾 \(endKey)  先頭 \(startKey)")
            let (endSettle, startSettle) = (median(session.map(\.end.settle)), median(session.map(\.start.settle)))
            print("    手を止めたあとのCPU（ms）    末尾 \(endSettle)  先頭 \(startSettle)")
            let unscrolled = session.allSatisfy(\.scrolled) ? "" : "（スクロールしなかった回あり）"
            print("    1回のスクロールのCPU（ms）   \(median(session.map(\.scroll)))\(unscrolled)")
            let resizeTime = median(session.map(\.resizeTime), format: "%.0f")
            print("    大きさの変更（ms）           CPU \(median(session.map(\.resize)))  落ち着くまで \(resizeTime)")
            let (memory, peakMemory) = (median(session.map(\.memory)), median(session.map(\.peakMemory)))
            print("    操作後のメモリ（MB）         \(memory)  最大 \(peakMemory)")
            print("    入力の取りこぼし（字）       \(median(session.map(\.missingCharacters), format: "%.0f"))")
        }
    }
} catch {
    print(error)
    exit(1)
}
