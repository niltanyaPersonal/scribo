import AVFoundation
import UIKit

/// Graba y reproduce audio de clase. Solo hay una grabación a la vez en toda la app.
@MainActor
final class Recorder: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = Recorder()
    @Published private(set) var recording: (doc: UUID, id: UUID, started: Date)?
    @Published private(set) var playing: UUID?
    @Published private(set) var paused = false
    /// Unos 15 MB por hora: de sobra para voz.
    nonisolated static let format: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000]
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private weak var session: DocumentSession?

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            let ended = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
            MainActor.assumeIsolated { Recorder.shared.interrupted(ended: ended) }
        }
    }

    /// Una llamada o Siri paran el micrófono; después se sigue en el mismo fichero.
    private func interrupted(ended: Bool) {
        guard let r = recorder else { return }
        if ended {
            try? AVAudioSession.sharedInstance().setActive(true)
            paused = !r.record()
        } else { paused = true }
    }

    func start(in s: DocumentSession) async throws {
        guard recording == nil else { throw Assistant.Failure(errorDescription: "Ya hay una grabación en marcha.") }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw Assistant.Failure(errorDescription: "Scribo no tiene permiso para usar el micrófono. Actívalo en Ajustes del iPad → Scribo.")
        }
        stopPlaying()
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audio.setActive(true)
        // CAF y no M4A: si la app se cierra de golpe, lo grabado hasta entonces se puede abrir.
        let name = "\(UUID().uuidString).caf", url = s.store.assetURL(s.document.id, name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let r = try AVAudioRecorder(url: url, settings: Self.format)
        guard r.record() else { throw Assistant.Failure(errorDescription: "No se ha podido empezar a grabar.") }
        let now = Date()
        let item = Recording(asset: name, name: "Clase del " + now.formatted(.dateTime.day().month().hour().minute()), date: now)
        // Se apunta al empezar: aunque la app se cierre, la grabación aparece en el cuaderno.
        s.mutate { $0.recordings = ($0.recordings ?? []) + [item] }
        recorder = r
        session = s
        paused = false
        recording = (s.document.id, item.id, now)
    }

    var elapsed: Double { recorder?.currentTime ?? 0 }

    func stop() {
        guard let r = recorder, let now = recording else { return }
        let seconds = r.currentTime
        r.stop()
        recorder = nil
        recording = nil
        paused = false
        session?.mutate { d in if let i = d.recordings?.firstIndex(where: { $0.id == now.id }) { d.recordings?[i].seconds = seconds } }
        session = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Al cerrar un cuaderno se termina su grabación, para no seguir escuchando sin que se vea.
    func close(_ doc: UUID) { if recording?.doc == doc { stop() }; stopPlaying() }

    func toggle(_ r: Recording, url: URL) throws {
        if playing == r.id { stopPlaying(); return }
        guard recording == nil else { throw Assistant.Failure(errorDescription: "Termina la grabación antes de escuchar otra.") }
        stopPlaying()
        try AVAudioSession.sharedInstance().setCategory(.playback)
        try AVAudioSession.sharedInstance().setActive(true)
        let p = try AVAudioPlayer(contentsOf: url)
        p.delegate = self
        guard p.play() else { throw Assistant.Failure(errorDescription: "No se puede reproducir esta grabación.") }
        player = p
        playing = r.id
    }

    func stopPlaying() {
        player?.stop()
        player = nil
        playing = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { Task { @MainActor in self.stopPlaying() } }
}
