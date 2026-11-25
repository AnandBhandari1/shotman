import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

public final class Recorder: @unchecked Sendable {
    private enum State {
        case idle, starting, recording(Recording, SCStream), stopping
    }

    private let options: RecordOptions
    private let lock = NSLock()
    private var state = State.idle

    public init(options: RecordOptions) {
        self.options = options
    }

    public func start() async throws {
        try lock.withLock {
            guard case .idle = state else {
                throw ShotmanError.recordingFailed("recorder is busy")
            }
            state = .starting
        }

        do {
            guard let fps = Int32(exactly: options.fps), fps > 0 else {
                throw ShotmanError.badArgument("frame rate must be positive")
            }
            let prepared = try await Capture.prepare(options.target)
            if options.mic, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                throw ShotmanError.recordingFailed("microphone permission denied")
            }
            let url = try Output.resolve(options.output, prefix: "Recording", ext: "mp4")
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

            let recording = try Recording(config: config, microphone: options.mic, url: url)
            let stream = try await recording.start(prepared)
            lock.withLock { state = .recording(recording, stream) }
        } catch {
            lock.withLock { state = .idle }
            throw error
        }
    }

    public func stop() async throws -> URL {
        let (recording, stream) = try lock.withLock {
            guard case .recording(let recording, let stream) = state else {
                throw ShotmanError.recordingFailed("recorder is not recording")
            }
            state = .stopping
            return (recording, stream)
        }
        defer { lock.withLock { state = .idle } }
        return try await recording.stop(stream)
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
    private weak var stream: SCStream?
    private var startTime: CMTime?
    private var lastVideoSample: CMSampleBuffer?
    private var streamError: Error?
    private var writeError: Error?
    private var finishing = false

    init(config: SCStreamConfiguration, microphone: Bool, url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        self.writer = writer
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
    }

    func start(_ prepared: Capture.Prepared) async throws -> SCStream {
        let stream = SCStream(filter: prepared.filter, configuration: prepared.config, delegate: self)
        self.stream = stream
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if systemAudioInput != nil {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        if #available(macOS 15.0, *), microphoneInput != nil {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        }

        guard writer.startWriting() else {
            throw writer.error ?? ShotmanError.recordingFailed("could not start writing")
        }
        do {
            guard await setMicrophoneRunning(true) else {
                throw ShotmanError.recordingFailed("could not start microphone capture")
            }
            try await stream.startCapture()
        } catch {
            _ = await setMicrophoneRunning(false)
            queue.sync {
                finishing = true
                writer.cancelWriting()
            }
            throw error
        }
        return stream
    }

    func stop(_ stream: SCStream) async throws -> URL {
        let finalFrameTime = CMClockGetTime(stream.synchronizationClock ?? CMClockGetHostTimeClock()) - frameInterval
        var stopError: Error?
        do {
            try await stream.stopCapture()
        } catch {
            stopError = error
        }
        _ = await setMicrophoneRunning(false)

        let captureError = try queue.sync {
            finishing = true
            do {
                if let error = writeError ?? writer.error { throw error }
                guard let lastVideoSample else {
                    throw streamError ?? stopError ?? ShotmanError.recordingFailed("no complete video frames captured")
                }
                if finalFrameTime > lastVideoSample.presentationTimeStamp, videoInput.isReadyForMoreMediaData {
                    let timing = CMSampleTimingInfo(duration: frameInterval, presentationTimeStamp: finalFrameTime, decodeTimeStamp: .invalid)
                    let finalSample = try CMSampleBuffer(copying: lastVideoSample, withNewTiming: [timing])
                    append(finalSample, to: videoInput)
                    if let writeError { throw writeError }
                }
                return streamError ?? stopError
            } catch {
                writer.cancelWriting()
                throw error
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? ShotmanError.recordingFailed("could not finish writing")
        }
        if let captureError { throw captureError }
        return writer.outputURL
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.streamError = error }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finishing, writeError == nil, sample.isValid, CMSampleBufferDataIsReady(sample),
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
        guard !finishing, writeError == nil, startTime != nil, sample.isValid, CMSampleBufferDataIsReady(sample),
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
            writeError = error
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
            writeError = writer.error ?? ShotmanError.recordingFailed("could not write \(input.mediaType.rawValue) sample")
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
