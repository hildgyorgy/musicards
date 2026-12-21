#if os(macOS) || os(iOS)
import AudioToolbox

nonisolated enum ExtAudioFileFormat {
    static func readSourceFormat(
        from file: ExtAudioFileRef, errorMessage: String
    ) throws -> AudioStreamBasicDescription {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = ExtAudioFileGetProperty(
            file,
            kExtAudioFileProperty_FileDataFormat,
            &size,
            &format
        )
        guard status == noErr else {
            throw NativePlaybackEngineError(
                errorMessage,
                status: status
            )
        }
        return format
    }

    static func setClientFormat(
        on file: ExtAudioFileRef,
        sampleRate: Double,
        channelCount: UInt32,
        bytesPerFrame: UInt32,
        errorMessage: String
    ) throws {
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channelCount,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let status = ExtAudioFileSetProperty(
            file,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &format
        )
        guard status == noErr else {
            throw NativePlaybackEngineError(
                errorMessage,
                status: status
            )
        }
    }

    static func readFrameCount(
        from file: ExtAudioFileRef, errorMessage: String
    ) throws -> UInt64 {
        var frameCount: Int64 = 0
        var size = UInt32(MemoryLayout<Int64>.size)
        let status = ExtAudioFileGetProperty(
            file,
            kExtAudioFileProperty_FileLengthFrames,
            &size,
            &frameCount
        )
        guard status == noErr, frameCount > 0 else {
            throw NativePlaybackEngineError(
                errorMessage,
                status: status
            )
        }
        return UInt64(frameCount)
    }
}
#endif
