// Diagnostic-only crash reporting used by troubleshooting builds.
// Captures stderr, uncaught exceptions, fatal signals and a breadcrumb trace,
// then presents the previous run's report on the next launch and copies it to
// the pasteboard so it can be sent to the developer without a Mac.
import Foundation

#if os(iOS)
import UIKit

public enum CrashDiagnostics {
    private static let traceLimit = 800_000
    private static var traceFD: Int32 = -1
    private static var traceBytes = 0
    private static var pendingReport: String?
    private static var observersInstalled = false

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }
    private static var traceURL: URL { documents.appendingPathComponent("coda_trace.log") }
    private static var stderrURL: URL { documents.appendingPathComponent("coda_stderr.log") }
    private static var crashURL: URL { documents.appendingPathComponent("coda_crash.txt") }
    private static var signalURL: URL { documents.appendingPathComponent("coda_signal.txt") }

    public static func install() {
        // Read the previous run before its files are replaced.
        let previousTrace = (try? String(contentsOf: traceURL, encoding: .utf8)) ?? ""
        let previousCrash = (try? String(contentsOf: crashURL, encoding: .utf8)) ?? ""
        let previousStderr = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
        let previousSignal = (try? String(contentsOf: signalURL, encoding: .utf8)) ?? ""
        let endedAbnormally = !previousTrace.isEmpty && !previousTrace.contains("session:background")
        var parts: [String] = []
        if !previousSignal.isEmpty { parts.append("===== SIGNAL =====\n" + previousSignal) }
        if !previousCrash.isEmpty { parts.append("===== NSException =====\n" + previousCrash) }
        if !previousStderr.isEmpty { parts.append("===== STDERR (tail) =====\n" + String(previousStderr.suffix(8000))) }
        if !previousTrace.isEmpty { parts.append("===== TRACE (tail) =====\n" + String(previousTrace.suffix(14000))) }
        if endedAbnormally || !previousCrash.isEmpty || !previousSignal.isEmpty {
            pendingReport = parts.joined(separator: "\n")
        }

        try? "".write(to: crashURL, atomically: true, encoding: .utf8)
        try? "".write(to: signalURL, atomically: true, encoding: .utf8)
        _ = stderrURL.path.withCString { freopen($0, "w", stderr) }
        setvbuf(stderr, nil, _IONBF, 0)
        traceFD = open(traceURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        traceBytes = 0

        NSSetUncaughtExceptionHandler { exception in
            CrashDiagnostics.recordException(exception)
        }
        for sig in [SIGABRT, SIGILL, SIGSEGV, SIGBUS, SIGTRAP, SIGFPE] {
            signal(sig) { received in
                CrashDiagnostics.recordSignal(received)
                signal(received, SIG_DFL)
                raise(received)
            }
        }
        installLifecycle()
        trace("session:start")
    }

    private static func recordException(_ exception: NSException) {
        let text = "name=\(exception.name.rawValue)\nreason=\(exception.reason ?? "")\n"
            + exception.callStackSymbols.joined(separator: "\n") + "\n"
        try? text.write(to: crashURL, atomically: true, encoding: .utf8)
    }

    private static func recordSignal(_ sig: Int32) {
        let fd = open(signalURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        let text = "CRASH SIGNAL \(sig)\n"
        _ = text.withCString { write(fd, $0, strlen($0)) }
        close(fd)
    }

    private static func installLifecycle() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            trace("session:background")
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            trace("session:foreground")
        }
    }

    public static func trace(_ message: String) {
        guard traceFD >= 0, traceBytes < traceLimit else { return }
        let stamp = String(format: "%.3f", Date().timeIntervalSince1970)
        let line = "[" + stamp + "] " + message + "\n"
        let result = line.withCString { write(traceFD, $0, strlen($0)) }
        if result > 0 { traceBytes += result }
    }

    public static func presentReportIfNeeded() {
        guard let report = pendingReport, !report.isEmpty else { return }
        pendingReport = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard let top = topViewController() else { return }
            let text = "上次运行异常终止。以下为诊断日志，已自动复制到剪贴板，请直接粘贴发给开发者。\n\n" + report
            UIPasteboard.general.string = text
            top.present(DiagnosticReportViewController(report: text), animated: true)
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let windows = scene?.windows ?? []
        guard var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

private final class DiagnosticReportViewController: UIViewController {
    private var report: String

    init(report: String) {
        self.report = report
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.report = ""
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.isUserInteractionEnabled = true

        let title = UILabel()
        title.text = "诊断日志已复制到剪贴板，请粘贴发给开发者"
        title.font = .preferredFont(forTextStyle: .headline)
        title.numberOfLines = 0
        title.translatesAutoresizingMaskIntoConstraints = false

        let textView = UITextView()
        textView.text = report
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.backgroundColor = .secondarySystemBackground
        textView.translatesAutoresizingMaskIntoConstraints = false

        let copyButton = UIButton(type: .system)
        copyButton.setTitle("再次复制", for: .normal)
        copyButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        copyButton.addTarget(self, action: #selector(copyReport), for: .touchUpInside)
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        let closeButton = UIButton(type: .system)
        closeButton.setTitle("关闭", for: .normal)
        closeButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        closeButton.addTarget(self, action: #selector(closeReport), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(title)
        view.addSubview(textView)
        view.addSubview(copyButton)
        view.addSubview(closeButton)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            textView.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            textView.bottomAnchor.constraint(equalTo: copyButton.topAnchor, constant: -10),
            copyButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            copyButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            closeButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            closeButton.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            copyButton.widthAnchor.constraint(equalTo: closeButton.widthAnchor, multiplier: 3),
        ])
    }

    @objc private func copyReport() {
        UIPasteboard.general.string = report
    }

    @objc private func closeReport() {
        UIPasteboard.general.string = report
        dismiss(animated: true)
    }
}
#else
public enum CrashDiagnostics {
    public static func install() {}
    public static func trace(_ message: String) {}
    public static func presentReportIfNeeded() {}
}
#endif
