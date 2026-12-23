import AVFoundation
import Foundation

/// Private process for decoding and pitch-preserving speed changes. No recognition here.
enum RecordingMedia {
    enum Issue: Error { case invalid }
    static func start(_ args: [String]) -> Never {
        Task.detached {
            do {
                if args.count == 2, args.first == "download" {
                    try FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: args[1]))
                    FileHandle.standardOutput.write(Data("{}".utf8))
                    exit(0)
                }
                guard args.count == 1 || args.count == 5 else { throw Issue.invalid }
                let source = URL(fileURLWithPath: args[0])
                let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let duration = try await asset.load(.duration)
                guard duration.seconds.isFinite, duration.seconds > 0,
                    let track = try await asset.loadTracks(withMediaType: .audio).first
                else { throw Issue.invalid }
                var data: [String: Any] = ["duration": duration.seconds]
                if args.count == 1 {
                    if let creation = try await asset.load(.creationDate),
                        let value = try await creation.load(.dateValue)
                    {
                        data["created"] = value.timeIntervalSince1970
                    }
                } else {
                    guard let from = Double(args[1]), let to = Double(args[2]), let speed = Double(args[3]),
                        from >= 0, to > from, to <= duration.seconds + 0.05, to - from <= 1200,
                        [1.0, 1.5].contains(speed)
                    else { throw Issue.invalid }
                    let dst = URL(fileURLWithPath: args[4])
                    guard !FileManager.default.fileExists(atPath: dst.path), dst.pathExtension == "m4a" else {
                        throw Issue.invalid
                    }
                    let mix = AVMutableComposition()
                    guard
                        let lane = mix.addMutableTrack(
                            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                    else { throw Issue.invalid }
                    let span = CMTimeRange(
                        start: CMTime(seconds: from, preferredTimescale: 48000),
                        end: min(duration, CMTime(seconds: to, preferredTimescale: 48000)))
                    try lane.insertTimeRange(span, of: track, at: .zero)
                    lane.scaleTimeRange(
                        CMTimeRange(start: .zero, duration: span.duration),
                        toDuration: CMTimeMultiplyByFloat64(span.duration, multiplier: 1 / speed))
                    guard let session = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetAppleM4A)
                    else { throw Issue.invalid }
                    session.audioTimePitchAlgorithm = .timeDomain
                    try await session.export(to: dst, as: .m4a)
                    let actual = try await AVURLAsset(url: dst).load(.duration).seconds
                    guard abs(actual - (to - from) / speed) < 0.25 else { throw Issue.invalid }
                    data["rendered"] = actual
                }
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: data))
                exit(0)
            } catch { exit(65) }
        }
        dispatchMain()
    }
}
