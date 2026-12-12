import AVFoundation
import CoreMedia
import Darwin
import Foundation
import ScreenCaptureKit

public final class Recorder: @unchecked Sendable {
    private typealias Session = (recording: Recording, stream: SCStream)

    private enum State {
        case idle
        case active(Task<Session, Error>)
        case stopping(Task<URL, Error>)
    }

    private let options: RecordOptions
    private let lock = NSLock()
    private var state = State.idle
    private var failureHandler: (@Sendable (Error) -> Void)?

    public var onFailure: (@Sendable (Error) -> Void)? {
        get { lock.withLock { failureHandler } }
        set { lock.withLock { failureHandler = newValue } }
    }

    public init(options: RecordOptions) {
        self.options = options
    }

    public func start() async throws {
        let startup = try lock.withLock {
            guard case .idle = state else {
                throw ShotmanError.recordingFailed("recorder is busy")
            }
            let task = Task<Session, Error> {
                do {
                    return try await self.startRecording()
                } catch {
                    self.lock.withLock {
                        if case .active = self.state { self.state = .idle }
                    }
                    throw error
                }
            }
            state = .active(task)
            return task
        }
        _ = try await startup.value
    }

    private func startRecording() async throws -> Session {
        guard let fps = Int32(exactly: options.fps), fps > 0 else {
            throw ShotmanError.badArgument("frame rate must be positive")
        }
        let prepared = try await Capture.prepare(options.target, showsCursor: options.showsCursor)
        if options.mic, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            throw ShotmanError.recordingFailed("microphone permission denied")
        }
        let config = prepared.config
        config.minimumFrameInterval = CMTime(value: 1, timescale: fps)
        config.width = max(2, config.width - config.width % 2)
        config.height = max(2, config.height - config.height % 2)
        config.capturesAudio = options.systemAudio
        config.sampleRate = 48_000
        config.channelCount = 2
        if #available(macOS 15.0, *) {
            config.captureMicrophone = options.mic
        }

        let recording = try Output.withRecordingURL(options.output) { url in
            try Recording(config: config, microphone: options.mic, url: url) { [weak self] error in
                self?.onFailure?(error)
            }
        }
        return (recording, try await recording.start(prepared))
    }

    public func stop() async throws -> URL {
        let shutdown = try lock.withLock {
            switch state {
            case .idle:
                throw ShotmanError.recordingFailed("recorder is not recording")
            case .active(let startup):
                let task = Task<URL, Error> {
                    defer { self.lock.withLock { self.state = .idle } }
                    let session = try await startup.value
                    return try await session.recording.stop(session.stream)
                }
                state = .stopping(task)
                return task
            case .stopping(let task):
                return task
            }
        }
        return try await shutdown.value
    }
}

private final class Recording: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "Shotman.recording.samples")
    private let microphoneQueue = DispatchQueue(label: "Shotman.recording.microphone")
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let microphoneInput: AVAssetWriterInput?
    private let microphoneSession: AVCaptureSession?
    private let frameInterval: CMTime
    private let onFailure: @Sendable (Error) -> Void
    private weak var stream: SCStream?
    private var startTime: CMTime?
    private var lastVideoSample: CMSampleBuffer?
    private var streamError: Error?
    private var failure: Error?
    private var stopContinuation: CheckedContinuation<Error?, Never>?
    private var writerMonitor: DispatchSourceTimer?
    private var finishing = false

    init(config: SCStreamConfiguration, microphone: Bool, url: URL, onFailure: @escaping @Sendable (Error) -> Void) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        self.writer = writer
        self.onFailure = onFailure
        frameInterval = config.minimumFrameInterval
        videoInput = try Self.addInput(to: writer, type: .video, settings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: config.width,
            AVVideoHeightKey: config.height
        ])
        systemAudioInput = config.capturesAudio ? try Self.addAudioInput(to: writer, channels: config.channelCount) : nil
        microphoneInput = microphone ? try Self.addAudioInput(to: writer, channels: 1) : nil
        if #available(macOS 15.0, *) {
            microphoneSession = nil
        } else {
            microphoneSession = microphone ? AVCaptureSession() : nil
        }
        super.init()
        if let microphoneSession {
            try configureMicrophone(microphoneSession)
        }
        guard writer.startWriting() else {
            throw writer.error ?? ShotmanError.recordingFailed("could not start writing")
        }
    }

    func start(_ prepared: Capture.Prepared) async throws -> SCStream {
        let stream = SCStream(filter: prepared.filter, configuration: prepared.config, delegate: self)
        self.stream = stream
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if systemAudioInput != nil {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            }
            if #available(macOS 15.0, *), microphoneInput != nil {
                try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
            }
            guard await setMicrophoneRunning(true) else {
                throw ShotmanError.recordingFailed("could not start microphone capture")
            }
            try await stream.startCapture()
        } catch {
            _ = await setMicrophoneRunning(false)
            queue.sync {
                finishing = true
                if writer.status == .writing { writer.cancelWriting() }
            }
            throw error
        }
        queue.sync {
            let monitor = DispatchSource.makeTimerSource(queue: queue)
            monitor.schedule(deadline: .now(), repeating: .milliseconds(500), leeway: .milliseconds(100))
            monitor.setEventHandler { [weak self] in
                guard let self, writer.status == .failed else { return }
                reportFailure(writer.error ?? ShotmanError.recordingFailed("writer failed"))
            }
            writerMonitor = monitor
            monitor.resume()
        }
        return stream
    }

    func stop(_ stream: SCStream) async throws -> URL {
        let finalFrameTime = CMClockGetTime(stream.synchronizationClock ?? CMClockGetHostTimeClock()) - frameInterval
        let stopError = await stopCapture(stream)
        _ = await setMicrophoneRunning(false)

        let captureError = try queue.sync {
            finishing = true
            writerMonitor?.cancel()
            writerMonitor = nil
            guard writer.status == .writing else {
                throw writer.error ?? failure ?? stopError ?? ShotmanError.recordingFailed("writer is not writing")
            }
            guard let lastVideoSample else {
                writer.cancelWriting()
                throw failure ?? stopError ?? ShotmanError.recordingFailed("no complete video frames captured")
            }
            if failure == nil, stopError == nil, finalFrameTime > lastVideoSample.presentationTimeStamp,
               videoInput.isReadyForMoreMediaData {
                let timing = CMSampleTimingInfo(duration: frameInterval, presentationTimeStamp: finalFrameTime, decodeTimeStamp: .invalid)
                if let finalSample = try? CMSampleBuffer(copying: lastVideoSample, withNewTiming: [timing]) {
                    append(finalSample, to: videoInput)
                }
            }
            if writer.status == .writing {
                writer.endSession(atSourceTime: max(finalFrameTime, lastVideoSample.presentationTimeStamp) + frameInterval)
            }
            guard writer.status == .writing else {
                throw writer.error ?? failure ?? ShotmanError.recordingFailed("writer failed")
            }
            return failure ?? stopError
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? ShotmanError.recordingFailed("could not finish writing")
        }
        writer.outputURL.withUnsafeFileSystemRepresentation { path in
            if let path { _ = Darwin.chmod(path, 0o600) }
        }
        if let captureError { throw captureError }
        return writer.outputURL
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            self.streamError = error
            self.reportFailure(error)
            self.completeStop(error)
        }
    }

    private func stopCapture(_ stream: SCStream) async -> Error? {
        await withCheckedContinuation { continuation in
            let shouldStop = queue.sync {
                if let error = streamError {
                    continuation.resume(returning: error)
                    return false
                }
                stopContinuation = continuation
                return true
            }
            guard shouldStop else { return }
            stream.stopCapture { error in
                self.queue.async { self.completeStop(error) }
            }
        }
    }

    private func completeStop(_ error: Error?) {
        let continuation = stopContinuation
        stopContinuation = nil
        continuation?.resume(returning: error)
    }

    private func reportFailure(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        guard !finishing else { return }
        let handler = onFailure
        DispatchQueue.global().async { handler(error) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finishing, failure == nil, sample.isValid, CMSampleBufferDataIsReady(sample),
              sample.presentationTimeStamp.isNumeric else { return }
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: status) == .complete else { return }
            if startTime == nil {
                guard writer.status == .writing else { return }
                writer.startSession(atSourceTime: sample.presentationTimeStamp)
                startTime = sample.presentationTimeStamp
            }
            if append(sample, to: videoInput) {
                lastVideoSample = sample
            }
        case .audio:
            appendAudio(sample, to: systemAudioInput)
        case .microphone:
            appendAudio(sample, to: microphoneInput)
        @unknown default:
            break
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finishing, failure == nil, startTime != nil, sample.isValid, CMSampleBufferDataIsReady(sample),
              let microphoneClock = microphoneSession?.synchronizationClock else { return }
        let screenClock = stream?.synchronizationClock ?? CMClockGetHostTimeClock()
        do {
            let timings = try sample.sampleTimingInfos().map { timing in
                var timing = timing
                timing.presentationTimeStamp = CMSyncConvertTime(timing.presentationTimeStamp, from: microphoneClock, to: screenClock)
                return timing
            }
            let synchronizedSample = try CMSampleBuffer(copying: sample, withNewTiming: timings)
            appendAudio(synchronizedSample, to: microphoneInput)
        } catch {
            reportFailure(error)
        }
    }

    private func appendAudio(_ sample: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard let input, let startTime, sample.presentationTimeStamp.isNumeric,
              sample.presentationTimeStamp >= startTime else { return }
        append(sample, to: input)
    }

    @discardableResult
    private func append(_ sample: CMSampleBuffer, to input: AVAssetWriterInput) -> Bool {
        guard input.isReadyForMoreMediaData else { return false }
        guard input.append(sample) else {
            reportFailure(writer.error ?? ShotmanError.recordingFailed("could not write \(input.mediaType.rawValue) sample"))
            return false
        }
        return true
    }

    private func configureMicrophone(_ session: AVCaptureSession) throws {
        guard let device = AVCaptureDevice.default(for: .audio) else {
            throw ShotmanError.recordingFailed("no microphone found")
        }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input) else {
            throw ShotmanError.recordingFailed("could not add microphone input")
        }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            throw ShotmanError.recordingFailed("could not add microphone output")
        }
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
    }

    private func setMicrophoneRunning(_ running: Bool) async -> Bool {
        guard microphoneSession != nil else { return true }
        return await withCheckedContinuation { continuation in
            microphoneQueue.async {
                guard let session = self.microphoneSession else {
                    continuation.resume(returning: false)
                    return
                }
                if running {
                    session.startRunning()
                } else {
                    session.stopRunning()
                }
                continuation.resume(returning: session.isRunning == running)
            }
        }
    }

    private static func addInput(to writer: AVAssetWriter, type: AVMediaType, settings: [String: Any]) throws -> AVAssetWriterInput {
        guard writer.canApply(outputSettings: settings, forMediaType: type) else {
            throw ShotmanError.recordingFailed("unsupported \(type.rawValue) encoding settings")
        }
        let input = AVAssetWriterInput(mediaType: type, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw ShotmanError.recordingFailed("could not add \(type.rawValue) track")
        }
        writer.add(input)
        return input
    }

    private static func addAudioInput(to writer: AVAssetWriter, channels: Int) throws -> AVAssetWriterInput {
        try addInput(to: writer, type: .audio, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: channels * 64_000
        ])
    }
}
