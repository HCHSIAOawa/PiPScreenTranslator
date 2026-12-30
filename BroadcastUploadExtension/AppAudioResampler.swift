import AVFoundation
import CoreMedia
import Foundation

/// Converts arbitrary ReplayKit `.audioApp` `CMSampleBuffer` audio (44.1/48 kHz, mono/stereo,
/// big-endian or little-endian Int16 / Float32 / Int32, interleaved or planar) into uniform
/// **16,000 Hz mono Int16 Little-Endian PCM** 100 ms datagrams (`3,208` bytes each).
///
/// ReplayKit `.audioApp` captures digital PCM audio BEFORE iOS's hardware volume/mute stage,
/// so speech recognition works even when the device is completely muted (0% volume).
/// Total memory footprint stays under ~64 KB — safely within iOS's 50 MB extension cap.
final class AppAudioResampler {
    private let targetSampleRate: Double = SharedConfig.audioSampleRate
    private let samplesPerPacket: Int = 1600 // 100 ms @ 16 kHz (3,200 bytes PCM)

    private var resamplePhase: Double = 0
    private var accumulatedBytes: [UInt8] = []
    private var monoScratch: [Float] = []

    init() {
        accumulatedBytes.reserveCapacity(samplesPerPacket * 2 * 2)
        monoScratch.reserveCapacity(4096)
    }

    func reset() {
        resamplePhase = 0
        accumulatedBytes.removeAll(keepingCapacity: true)
    }

    /// Extracts PCM from `sampleBuffer`, mixes down to mono, resamples to 16 kHz Int16 LE,
    /// and returns zero or more ready-to-send framed UDP datagrams (`"PCM1"` + sampleRate + PCM).
    func process(sampleBuffer: CMSampleBuffer) -> [Data] {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else {
            return []
        }

        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mSampleRate > 0,
              asbd.mChannelsPerFrame > 0
        else {
            return []
        }

        // 1. Query exact AudioBufferList byte size first (handles any channel layout safely)
        var bufferListSizeNeeded = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, bufferListSizeNeeded > 0 else { return [] }

        let rawBufferList = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBufferList.deallocate() }
        let audioBufferListPtr = rawBufferList.assumingMemoryBound(to: AudioBufferList.self)

        var blockBuffer: CMBlockBuffer?
        let fetchStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard fetchStatus == noErr else { return [] }
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferListPtr)
        guard !buffers.isEmpty else { return [] }

        // 2. Decode into mono Float32 samples (-1.0 ... 1.0) while keeping CMBlockBuffer alive
        monoScratch.removeAll(keepingCapacity: true)
        withExtendedLifetime(blockBuffer) {
            extractMonoFloatSamples(from: buffers, asbd: asbd, into: &monoScratch)
        }
        let inputCount = monoScratch.count
        guard inputCount > 0 else { return [] }

        // 3. Linear-interpolation resample to 16 kHz Int16 Little-Endian
        let step = asbd.mSampleRate / targetSampleRate
        var phase = resamplePhase
        while phase < Double(inputCount) {
            let idx = Int(phase)
            let frac = Float(phase - Double(idx))
            let s0 = monoScratch[idx]
            let s1 = (idx + 1 < inputCount) ? monoScratch[idx + 1] : s0
            let interpolated = s0 + (s1 - s0) * frac

            let clamped = min(max(interpolated, -1.0), 1.0)
            let int16Sample = Int16(clamping: Int((clamped * 32767.0).rounded()))
            let bits = UInt16(bitPattern: int16Sample)
            accumulatedBytes.append(UInt8(bits & 0xFF))
            accumulatedBytes.append(UInt8((bits >> 8) & 0xFF))

            phase += step
        }
        resamplePhase = phase - Double(inputCount)

        // 4. Emit complete 100 ms packets (8-byte header + 3,200-byte PCM = 3,208 bytes)
        let pcmByteChunk = samplesPerPacket * 2
        guard accumulatedBytes.count >= pcmByteChunk else { return [] }

        var packets: [Data] = []
        let rateU32 = UInt32(targetSampleRate)
        let header: [UInt8] = [
            SharedConfig.audioPacketMagic[0],
            SharedConfig.audioPacketMagic[1],
            SharedConfig.audioPacketMagic[2],
            SharedConfig.audioPacketMagic[3],
            UInt8(rateU32 & 0xFF),
            UInt8((rateU32 >> 8) & 0xFF),
            UInt8((rateU32 >> 16) & 0xFF),
            UInt8((rateU32 >> 24) & 0xFF)
        ]

        var offset = 0
        while accumulatedBytes.count - offset >= pcmByteChunk {
            var packet = Data(capacity: 8 + pcmByteChunk)
            packet.append(contentsOf: header)
            accumulatedBytes.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    packet.append(base.advanced(by: offset), count: pcmByteChunk)
                }
            }
            packets.append(packet)
            offset += pcmByteChunk
        }

        if offset > 0 {
            accumulatedBytes.removeFirst(offset)
        }
        return packets
    }

    // MARK: - Endian- & Alignment-Safe PCM Extraction

    private func extractMonoFloatSamples(
        from buffers: UnsafeMutableAudioBufferListPointer,
        asbd: AudioStreamBasicDescription,
        into output: inout [Float]
    ) {
        let flags = asbd.mFormatFlags
        let isFloat = (flags & kAudioFormatFlagIsFloat) != 0
        let isBigEndian = (flags & kAudioFormatFlagIsBigEndian) != 0
        let isNonInterleaved = (flags & kAudioFormatFlagIsNonInterleaved) != 0
        let bitsPerChannel = Int(asbd.mBitsPerChannel)
        let bytesPerSample = bitsPerChannel / 8
        guard bytesPerSample == 2 || bytesPerSample == 4 else { return }

        if isNonInterleaved {
            // Each AudioBuffer holds one channel
            let channelCount = buffers.count
            guard channelCount > 0,
                  let firstData = buffers[0].mData,
                  buffers[0].mDataByteSize > 0
            else { return }
            _ = firstData

            let frameCount = Int(buffers[0].mDataByteSize) / bytesPerSample
            guard frameCount > 0 else { return }
            output.reserveCapacity(frameCount)

            let invChannels = 1.0 / Float(channelCount)
            for frame in 0..<frameCount {
                var sum: Float = 0
                let byteOffset = frame * bytesPerSample
                for ch in 0..<channelCount {
                    let buf = buffers[ch]
                    guard let ptr = buf.mData,
                          byteOffset + bytesPerSample <= Int(buf.mDataByteSize)
                    else { continue }
                    let bytes = ptr.assumingMemoryBound(to: UInt8.self)
                    sum += decodeSample(
                        bytes: bytes,
                        offset: byteOffset,
                        bytesPerSample: bytesPerSample,
                        isFloat: isFloat,
                        isBigEndian: isBigEndian
                    )
                }
                output.append(sum * invChannels)
            }
        } else {
            // Single interleaved AudioBuffer
            let buf = buffers[0]
            guard let ptr = buf.mData, buf.mDataByteSize > 0 else { return }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let bytesPerFrame = bytesPerSample * channels
            let frameCount = Int(buf.mDataByteSize) / bytesPerFrame
            guard frameCount > 0 else { return }
            output.reserveCapacity(frameCount)

            let bytes = ptr.assumingMemoryBound(to: UInt8.self)
            let invChannels = 1.0 / Float(channels)

            for frame in 0..<frameCount {
                var sum: Float = 0
                let frameOffset = frame * bytesPerFrame
                for ch in 0..<channels {
                    let sampleOffset = frameOffset + ch * bytesPerSample
                    sum += decodeSample(
                        bytes: bytes,
                        offset: sampleOffset,
                        bytesPerSample: bytesPerSample,
                        isFloat: isFloat,
                        isBigEndian: isBigEndian
                    )
                }
                output.append(sum * invChannels)
            }
        }
    }

    @inline(__always)
    private func decodeSample(
        bytes: UnsafePointer<UInt8>,
        offset: Int,
        bytesPerSample: Int,
        isFloat: Bool,
        isBigEndian: Bool
    ) -> Float {
        if bytesPerSample == 2 {
            // Signed 16-bit PCM (ReplayKit .audioApp is frequently Big-Endian Int16!)
            let b0 = UInt16(bytes[offset])
            let b1 = UInt16(bytes[offset + 1])
            let bits = isBigEndian ? ((b0 << 8) | b1) : (b0 | (b1 << 8))
            return Float(Int16(bitPattern: bits)) / 32768.0
        } else {
            let b0 = UInt32(bytes[offset])
            let b1 = UInt32(bytes[offset + 1])
            let b2 = UInt32(bytes[offset + 2])
            let b3 = UInt32(bytes[offset + 3])
            let bits: UInt32 = isBigEndian
                ? ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
                : (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
            if isFloat {
                return Float(bitPattern: bits)
            } else {
                return Float(Int32(bitPattern: bits)) / 2_147_483_648.0
            }
        }
    }
}
