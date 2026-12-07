import AIEngine
import Foundation
import MLXEngine
import Observation
import os

/// Forwards to whichever provider is active, so the chat never holds a stale one.
final class SwitchingProvider: LocalModelProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _current: any LocalModelProvider
    init(_ initial: any LocalModelProvider) { _current = initial }

    var current: any LocalModelProvider {
        get { lock.withLock { _current } }
        set { lock.withLock { _current = newValue } }
    }
    func generate(prompt: PromptPackage, options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        current.generate(prompt: prompt, options: options)
    }
    func cancel() async { await current.cancel() }
    var status: AsyncStream<ModelStatus> { current.status }
}

/// Installed models, which one is active, and the numbers Phase 4 needs measured on the phone.
@MainActor @Observable
final class ModelController {
    enum Activity: Equatable { case idle, importing(Double), installing(Double), verifying(Double), loading }

    private(set) var installed: [InstalledModel] = []
    /// Model folders sitting in Milo's folder in Files, ready to install.
    private(set) var waiting: [URL] = []
    private(set) var activeID: UUID?
    private(set) var activity = Activity.idle
    private(set) var diagnostics: MLXDiagnostics?
    /// Free memory at launch, logged so the entitlement can be checked (nil off-device).
    let launchAvailableMemory: Int?
    var problem: String?

    let provider: SwitchingProvider
    private let library: ModelLibrary?
    private let practice: any LocalModelProvider
    private var mlx: MLXModelProvider?
    private var work: Task<Void, Never>?
    private let defaults: UserDefaults
    private static let activeKey = "activeModelID"
    static let log = Logger(subsystem: "uk.victor.milo", category: "model")

    init(library: ModelLibrary?, practice: any LocalModelProvider = MockModelProvider(), defaults: UserDefaults = .standard) {
        self.library = library
        self.practice = practice
        self.defaults = defaults
        provider = SwitchingProvider(practice)
        launchAvailableMemory = DeviceMemory.available()
        if let m = launchAvailableMemory {
            Self.log.notice("Available memory at launch: \(m, privacy: .public) bytes")
        }
        library?.cleanUpStaging()
        refresh()
        let saved = defaults.string(forKey: Self.activeKey).flatMap(UUID.init(uuidString:))
        activate(installed.first { $0.id == saved }, persist: false)
    }

    static func live() -> ModelController { ModelController(library: try? .standard()) }

    var active: InstalledModel? { installed.first { $0.id == activeID } }
    var activeName: String { active?.name ?? "Practice brain" }
    var isBusy: Bool { activity != .idle }

    var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    func refresh() {
        installed = library?.installed() ?? []
        waiting = library?.waiting() ?? []
    }

    /// Where to put model folders, for the Model screen. Under LiveContainer this is inside its Data folder.
    var dropFolder: URL? { library?.dropFolder }

    /// Installs a model folder from Milo's folder in Files by moving it into place.
    func installWaiting(_ folder: URL) {
        guard let library, !isBusy else { return }
        activity = .installing(0)
        work = Task {
            do {
                let model = try await Task.detached(priority: .userInitiated) {
                    try await library.installWaiting(folder) { p in Task { @MainActor in self.updateInstall(p) } }
                }.value
                refresh()
                activate(model)   // a model you just installed is the one you want to use
            } catch is CancellationError {
                refresh()
            } catch {
                refresh()
                problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            activity = .idle
        }
    }

    /// For tests.
    func waitForWork() async { await work?.value }

    private func updateInstall(_ p: Double) { if case .installing = activity { activity = .installing(p) } }

    // MARK: Choosing

    /// nil selects the built-in practice brain.
    func select(_ model: InstalledModel?) {
        guard model?.id != activeID else { return }
        activate(model)
    }

    private func activate(_ model: InstalledModel?, persist: Bool = true) {
        let old = mlx
        Task { await old?.unload() }
        if let model, let library {
            let p = MLXModelProvider(directory: library.directory(for: model), weightsBytes: model.weightsBytes)
            mlx = p
            provider.current = p
            activeID = model.id
        } else {
            mlx = nil
            provider.current = practice
            activeID = nil
        }
        diagnostics = nil
        if persist { defaults.set(activeID?.uuidString, forKey: Self.activeKey) }
    }

    // MARK: Library

    /// Imports what the picker returned: one folder, or all the files inside a model folder.
    func importPicked(_ urls: [URL]) {
        guard let library, !isBusy, !urls.isEmpty else { return }
        let isFolder = urls.count == 1 && ((try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
        activity = .importing(0)
        work = Task {
            do {
                let model = try await Task.detached(priority: .userInitiated) {
                    let progress: @Sendable (Double) -> Void = { p in Task { @MainActor in self.updateImport(p) } }
                    return isFolder ? try await library.importFolder(urls[0], progress: progress)
                                    : try await library.importFiles(urls, progress: progress)
                }.value
                refresh()
                activate(model)   // a model you just installed is the one you want to use
            } catch is CancellationError {
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            activity = .idle
        }
    }

    private func updateImport(_ p: Double) { if case .importing = activity { activity = .importing(p) } }
    private func updateVerify(_ p: Double) { if case .verifying = activity { activity = .verifying(p) } }

    func cancelWork() { work?.cancel() }

    func verify(_ model: InstalledModel) {
        guard let library, !isBusy else { return }
        activity = .verifying(0)
        work = Task {
            do {
                let bad = try await Task.detached(priority: .userInitiated) {
                    try await library.verify(model) { p in Task { @MainActor in self.updateVerify(p) } }
                }.value
                problem = bad.isEmpty
                    ? "All \(model.files.count) files match their checksums."
                    : "These files are damaged or missing: \(bad.joined(separator: ", ")). Delete the model and import it again."
            } catch is CancellationError {
            } catch { problem = error.localizedDescription }
            activity = .idle
        }
    }

    func delete(_ model: InstalledModel) {
        if model.id == activeID { activate(nil) }
        do { try library?.delete(model) } catch { problem = error.localizedDescription }
        refresh()
    }

    // MARK: Memory

    func preload() {
        guard let mlx, !isBusy else { return }
        activity = .loading
        Task {
            do { try await mlx.preload() } catch { problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            activity = .idle
            await refreshDiagnostics()
        }
    }

    func unload() {
        guard let mlx else { return }
        Task { await mlx.unload(); await refreshDiagnostics() }
    }

    func refreshDiagnostics() async { diagnostics = await mlx?.diagnostics() }

    /// iOS is short of memory: free the model. The next message reloads it.
    func handleMemoryWarning() {
        Self.log.warning("Memory warning: unloading model")
        unload()
    }

    var availableMemoryNow: Int? { DeviceMemory.available() }
}
