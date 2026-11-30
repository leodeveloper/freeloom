import AVFoundation
import CoreMedia
import Foundation

public final class AudioMixer: @unchecked Sendable {
    public static let sampleRate: Double = 48_000
    public static let channels: UInt32 = 2

    private let lock = NSLock()
    private var systemAudioFIFO: [Float] = []
    private let maxFIFOSamples = 48_000 * 2 / 4 // 250ms stereo safety cap
    public private(set) var formatDescription: CMAudioFormatDescription?

    public init() {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: Self.channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var channelLayout = AudioChannelLayout()
        channelLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size,
            layout: &channelLayout,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        self.formatDescription = desc
    }

    public func reset() {
        lock.lock()
        systemAudioFIFO.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    public func enqueueSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        let samples = Self.extractInterleavedStereoFloat32(from: sampleBuffer, targetSampleRate: Self.sampleRate)
        enqueueStereoSystemSamples(samples)
    }

    public func enqueueStereoSystemSamples(_ samples: [Float]) {
        guard !samples.isEmpty else { return }

        lock.lock()
        systemAudioFIFO.append(contentsOf: samples)
        if systemAudioFIFO.count > maxFIFOSamples {
            let overflow = systemAudioFIFO.count - maxFIFOSamples
            systemAudioFIFO.removeFirst(overflow)
        }
        lock.unlock()
    }

    /// Mixes pre-extracted 48kHz stereo Float32 microphone samples with queued system audio.
    public func makeMixedSampleBuffer(
        fromStereoMicSamples micSamples: [Float],
        timestamp: CMTime,
        mixSystemAudio: Bool
    ) -> CMSampleBuffer? {
        guard !micSamples.isEmpty else { return nil }
        var mixed = micSamples

        if mixSystemAudio {
            lock.lock()
            let available = min(mixed.count, systemAudioFIFO.count)
            if available > 0 {
                for i in 0..<available {
                    mixed[i] = Self.softClip(mixed[i] + systemAudioFIFO[i])
                }
                systemAudioFIFO.removeFirst(available)
            }
            lock.unlock()
        }

        return makeSampleBuffer(from: mixed, pts: timestamp)
    }

    public func makeSampleBufferFromStereo(_ samples: [Float], timestamp: CMTime) -> CMSampleBuffer? {
        guard !samples.isEmpty else { return nil }
        return makeSampleBuffer(from: samples, pts: timestamp)
    }

    /// Mixes microphone audio with queued system audio (if enabled) and returns a 48kHz stereo Float32 CMSampleBuffer.
    public func processMicrophoneBuffer(
        _ sampleBuffer: CMSampleBuffer,
        timestamp: CMTime,
        mixSystemAudio: Bool
    ) -> (sampleBuffer: CMSampleBuffer?, rmsLevel: Float) {
        var micSamples = Self.extractInterleavedStereoFloat32(from: sampleBuffer, targetSampleRate: Self.sampleRate)
        guard !micSamples.isEmpty else { return (nil, 0) }

        let rms = Self.computeRMS(micSamples)

        if mixSystemAudio {
            lock.lock()
            let available = min(micSamples.count, systemAudioFIFO.count)
            if available > 0 {
                for i in 0..<available {
                    let combined = micSamples[i] + systemAudioFIFO[i]
                    micSamples[i] = Self.softClip(combined)
                }
                systemAudioFIFO.removeFirst(available)
            }
            lock.unlock()
        }

        let output = makeSampleBuffer(from: micSamples, pts: timestamp)
        return (output, rms)
    }

    /// Converts standalone system audio buffer into 48kHz stereo Float32 CMSampleBuffer when mic is disabled.
    public func processSystemOnlyBuffer(_ sampleBuffer: CMSampleBuffer, timestamp: CMTime) -> CMSampleBuffer? {
        let samples = Self.extractInterleavedStereoFloat32(from: sampleBuffer, targetSampleRate: Self.sampleRate)
        guard !samples.isEmpty else { return nil }
        return makeSampleBuffer(from: samples, pts: timestamp)
    }

    private func makeSampleBuffer(from interleavedStereo: [Float], pts: CMTime) -> CMSampleBuffer? {
        guard let formatDescription else { return nil }
        let frameCount = interleavedStereo.count / Int(Self.channels)
        guard frameCount > 0 else { return nil }

        let byteCount = interleavedStereo.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let status1 = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status1 == kCMBlockBufferNoErr, let block = blockBuffer else { return nil }

        let status2 = interleavedStereo.withUnsafeBytes { rawPtr in
            guard let baseAddress = rawPtr.baseAddress else { return OSStatus(-1) }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard status2 == kCMBlockBufferNoErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let status3 = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard status3 == noErr else { return nil }
        return sampleBuffer
    }

    public static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples {
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(samples.count))
        return min(max(rms * 3.5, 0), 1)
    }

    @inline(__always)
    private static func softClip(_ x: Float) -> Float {
        if x > 0.95 || x < -0.95 {
            return tanhf(x)
        }
        return x
    }

    public static func extractInterleavedStereoFloat32(
        from sampleBuffer: CMSampleBuffer,
        targetSampleRate: Double = sampleRate
    ) -> [Float] {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else {
            return []
        }
        let asbd = asbdPtr.pointee
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0, asbd.mFormatID == kAudioFormatLinearPCM else { return [] }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let channels = Int(asbd.mChannelsPerFrame)
        guard channels > 0 else { return [] }

        var neededSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard neededSize > 0 else { return [] }

        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: neededSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }
        let ablPtr = rawABL.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: neededSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return [] }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        guard !buffers.isEmpty, buffers[0].mData != nil, buffers[0].mDataByteSize > 0 else {
            return []
        }

        let bytesPerSample = max(1, Int(asbd.mBitsPerChannel) / 8)
        let samplesPerBufferFrame = isNonInterleaved ? 1 : channels
        let availableFrames = min(frameCount, Int(buffers[0].mDataByteSize) / (bytesPerSample * samplesPerBufferFrame))
        guard availableFrames > 0 else { return [] }

        var stereo = [Float](repeating: 0, count: availableFrames * 2)

        if isFloat && asbd.mBitsPerChannel == 32 {
            if isNonInterleaved {
                guard let leftPtr = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return [] }
                let hasRight = buffers.count > 1 && buffers[1].mData != nil && buffers[1].mDataByteSize >= buffers[0].mDataByteSize
                let rightPtr = hasRight ? buffers[1].mData!.assumingMemoryBound(to: Float.self) : leftPtr
                for i in 0..<availableFrames {
                    stereo[i * 2] = leftPtr[i]
                    stereo[i * 2 + 1] = rightPtr[i]
                }
            } else {
                guard let dataPtr = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return [] }
                if channels == 1 {
                    for i in 0..<availableFrames {
                        let s = dataPtr[i]
                        stereo[i * 2] = s
                        stereo[i * 2 + 1] = s
                    }
                } else {
                    for i in 0..<availableFrames {
                        stereo[i * 2] = dataPtr[i * channels]
                        stereo[i * 2 + 1] = dataPtr[i * channels + 1]
                    }
                }
            }
        } else if !isFloat && asbd.mBitsPerChannel == 16 {
            let scale: Float = 1.0 / Float(Int16.max)
            if isNonInterleaved {
                guard let leftPtr = buffers[0].mData?.assumingMemoryBound(to: Int16.self) else { return [] }
                let hasRight = buffers.count > 1 && buffers[1].mData != nil && buffers[1].mDataByteSize >= buffers[0].mDataByteSize
                let rightPtr = hasRight ? buffers[1].mData!.assumingMemoryBound(to: Int16.self) : leftPtr
                for i in 0..<availableFrames {
                    stereo[i * 2] = Float(leftPtr[i]) * scale
                    stereo[i * 2 + 1] = Float(rightPtr[i]) * scale
                }
            } else {
                guard let dataPtr = buffers[0].mData?.assumingMemoryBound(to: Int16.self) else { return [] }
                if channels == 1 {
                    for i in 0..<availableFrames {
                        let s = Float(dataPtr[i]) * scale
                        stereo[i * 2] = s
                        stereo[i * 2 + 1] = s
                    }
                } else {
                    for i in 0..<availableFrames {
                        stereo[i * 2] = Float(dataPtr[i * channels]) * scale
                        stereo[i * 2 + 1] = Float(dataPtr[i * channels + 1]) * scale
                    }
                }
            }
        } else if !isFloat && asbd.mBitsPerChannel == 32 {
            let scale: Float = 1.0 / Float(Int32.max)
            if isNonInterleaved {
                guard let leftPtr = buffers[0].mData?.assumingMemoryBound(to: Int32.self) else { return [] }
                let hasRight = buffers.count > 1 && buffers[1].mData != nil && buffers[1].mDataByteSize >= buffers[0].mDataByteSize
                let rightPtr = hasRight ? buffers[1].mData!.assumingMemoryBound(to: Int32.self) : leftPtr
                for i in 0..<availableFrames {
                    stereo[i * 2] = Float(leftPtr[i]) * scale
                    stereo[i * 2 + 1] = Float(rightPtr[i]) * scale
                }
            } else {
                guard let dataPtr = buffers[0].mData?.assumingMemoryBound(to: Int32.self) else { return [] }
                if channels == 1 {
                    for i in 0..<availableFrames {
                        let s = Float(dataPtr[i]) * scale
                        stereo[i * 2] = s
                        stereo[i * 2 + 1] = s
                    }
                } else {
                    for i in 0..<availableFrames {
                        stereo[i * 2] = Float(dataPtr[i * channels]) * scale
                        stereo[i * 2 + 1] = Float(dataPtr[i * channels + 1]) * scale
                    }
                }
            }
        } else {
            return []
        }

        let srcRate = asbd.mSampleRate
        if srcRate > 0 && abs(srcRate - targetSampleRate) > 1.0 {
            return resampleInterleavedStereo(stereo, fromRate: srcRate, toRate: targetSampleRate)
        }
        return stereo
    }

    public static func resampleInterleavedStereo(
        _ input: [Float],
        fromRate: Double,
        toRate: Double
    ) -> [Float] {
        let srcFrames = input.count / 2
        guard srcFrames > 1, fromRate > 0, toRate > 0 else { return input }
        let ratio = toRate / fromRate
        let dstFrames = max(1, Int((Double(srcFrames) * ratio).rounded()))
        var output = [Float](repeating: 0, count: dstFrames * 2)

        for i in 0..<dstFrames {
            let srcPos = Double(i) / ratio
            let idx0 = min(Int(srcPos), srcFrames - 1)
            let idx1 = min(idx0 + 1, srcFrames - 1)
            let frac = Float(srcPos - Double(idx0))

            output[i * 2] = input[idx0 * 2] * (1.0 - frac) + input[idx1 * 2] * frac
            output[i * 2 + 1] = input[idx0 * 2 + 1] * (1.0 - frac) + input[idx1 * 2 + 1] * frac
        }
        return output
    }
}
