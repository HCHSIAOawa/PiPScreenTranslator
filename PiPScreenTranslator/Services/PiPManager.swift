import AVFoundation
import AVKit
import Combine
import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// Renders translated text into CoreVideo pixel buffers wrapped in `CMSampleBuffer`
/// and feeds an `AVSampleBufferDisplayLayer` controlled by `AVPictureInPictureController`.
///
/// Active PiP keeps the Main App alive in the background so it can continue receiving
/// Darwin notifications and translating screen OCR text in real time.
@MainActor
final class PiPManager: NSObject, ObservableObject {
    let displayLayer = AVSampleBufferDisplayLayer()

    @Published private(set) var isPiPSupported: Bool = false
    @Published private(set) var isPiPPossible: Bool = false
    @Published private(set) var isPiPActive: Bool = false
    @Published private(set) var liveRenderSize: CGSize = .zero
    @Published private(set) var lastErrorMessage: String?
    @Published var style: PiPStyleSettings {
        didSet {
            style.save()
            scheduleThrottledRerender()
        }
    }

    private var pipController: AVPictureInPictureController?
    private var cancellables = Set<AnyCancellable>()
    private var keepAliveTimer: Timer?
    private var lastEnqueuedSize: CGSize = .zero
    private var lastStyleRenderTime: CFTimeInterval = 0
    private var pendingStyleRenderWork: DispatchWorkItem?
    private var currentTranslatedText: String = "準備好了，切去別的畫面就會自動翻譯"
    private var currentOriginalText: String?

    override init() {
        self.style = PiPStyleSettings.load()
        super.init()
        setupAudioSession()
        setupDisplayLayer()
        setupPiPController()
        rerenderCurrentContent()
    }

    deinit {
        keepAliveTimer?.invalidate()
        pendingStyleRenderWork?.cancel()
    }

    // MARK: - Public Controls

    func togglePiP() {
        if isPiPActive {
            stopPiP()
        } else {
            startPiP()
        }
    }

    func startPiP() {
        lastErrorMessage = nil
        setupAudioSession()

        guard isPiPSupported else {
            lastErrorMessage = "這台裝置不支援懸浮小窗。"
            return
        }

        // Ensure a fresh frame is enqueued right before starting PiP
        rerenderCurrentContent()

        guard let pipController else {
            lastErrorMessage = "小窗尚未準備好，請稍後再試。"
            return
        }

        if !pipController.isPictureInPicturePossible {
            lastErrorMessage = "小窗還沒準備好，請稍等一秒再按一次。"
            return
        }

        pipController.startPictureInPicture()
    }

    func stopPiP() {
        pipController?.stopPictureInPicture()
    }

    /// Updates the subtitle text shown inside the Picture-in-Picture window.
    func updateText(translated: String, original: String? = nil) {
        currentTranslatedText = translated
        currentOriginalText = original
        enqueueFrame(translated: translated, original: original)
    }

    /// Displays a status or error message inside the PiP window without overwriting bilingual context.
    func updateStatus(_ message: String) {
        currentTranslatedText = message
        currentOriginalText = nil
        enqueueFrame(translated: message, original: nil)
    }

    /// Updates the floating window shape ratio continuously (smoothly throttled during drag).
    func setAspectRatio(_ ratio: Double) {
        let clamped = min(max(ratio, PiPStyleSettings.minAspectRatio), PiPStyleSettings.maxAspectRatio)
        guard abs(style.aspectRatio - clamped) > 0.005 else { return }
        style.aspectRatio = clamped
    }

    /// Forces an immediate final crisp frame after a resize drag ends.
    func commitStyleRerender() {
        pendingStyleRenderWork?.cancel()
        pendingStyleRenderWork = nil
        rerenderCurrentContent()
    }

    /// Re-enqueues the latest frame (called when the host view lays out or foregrounds).
    func rerenderCurrentContent() {
        enqueueFrame(translated: currentTranslatedText, original: currentOriginalText)
    }

    private func scheduleThrottledRerender() {
        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = 0.075 // ~13 fps live PiP morphing while dragging
        let elapsed = now - lastStyleRenderTime

        pendingStyleRenderWork?.cancel()
        if elapsed >= minInterval {
            lastStyleRenderTime = now
            rerenderCurrentContent()
        } else {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastStyleRenderTime = CACurrentMediaTime()
                    self.rerenderCurrentContent()
                }
            }
            pendingStyleRenderWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (minInterval - elapsed), execute: work)
        }
    }

    // MARK: - Setup

    private func setupAudioSession() {
        do {
            try AudioSessionCoordinator.ensurePiPAudioSession()
        } catch {
            lastErrorMessage = "音訊設定失敗：\(error.localizedDescription)"
        }
    }

    private func setupDisplayLayer() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.clear.cgColor
    }

    private func setupPiPController() {
        isPiPSupported = AVPictureInPictureController.isPictureInPictureSupported()
        guard isPiPSupported else { return }

        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        // Hides +/- 15s skip controls for a cleaner subtitle floating bar
        controller.requiresLinearPlayback = true

        controller.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] possible in
                self?.isPiPPossible = possible
            }
            .store(in: &cancellables)

        controller.publisher(for: \.isPictureInPictureActive)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                self?.isPiPActive = active
            }
            .store(in: &cancellables)

        self.pipController = controller
    }

    private func startKeepAliveTimer() {
        keepAliveTimer?.invalidate()
        // Periodically check renderer health while PiP is active in background
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPiPActive else { return }
                if self.displayLayer.sampleBufferRenderer.status == .failed {
                    self.displayLayer.sampleBufferRenderer.flush()
                    self.rerenderCurrentContent()
                }
            }
        }
    }

    private func stopKeepAliveTimer() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
    }

    // MARK: - Frame Rendering

    private func enqueueFrame(translated: String, original: String?) {
        let size = style.effectiveRenderSize
        guard let sampleBuffer = createSampleBuffer(
            translated: translated,
            original: style.showBilingual ? original : nil,
            size: size,
            style: style
        ) else {
            return
        }

        let renderer = displayLayer.sampleBufferRenderer
        // Flushing when pixel dimensions change causes iOS PiP to immediately resize to the new aspect ratio.
        if renderer.status == .failed || (lastEnqueuedSize != .zero && lastEnqueuedSize != size) {
            renderer.flush()
        }
        lastEnqueuedSize = size
        renderer.enqueue(sampleBuffer)
    }

    private func createSampleBuffer(
        translated: String,
        original: String?,
        size: CGSize,
        style: PiPStyleSettings
    ) -> CMSampleBuffer? {
        let width = Int(size.width)
        let height = Int(size.height)

        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: kCFBooleanTrue as Any,
            kCVPixelBufferCGBitmapContextCompatibilityKey: kCFBooleanTrue as Any,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]

        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue

        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let fullRect = CGRect(origin: .zero, size: size)

        // Background fill
        context.setFillColor(style.theme.backgroundColor.cgColor)
        context.fill(fullRect)

        // Subtle inner border for clarity over bright games/videos
        context.setStrokeColor(style.theme.borderColor.cgColor)
        context.setLineWidth(3.0)
        context.stroke(fullRect.insetBy(dx: 1.5, dy: 1.5))

        // Flip coordinate system to UIKit top-left origin for NSString/NSAttributedString drawing
        UIGraphicsPushContext(context)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1.0, y: -1.0)

        drawSubtitleContent(
            translated: translated,
            original: original,
            in: fullRect,
            style: style
        )

        UIGraphicsPopContext()

        var formatDescription: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescriptionOut: &formatDescription
        )
        guard let desc = formatDescription else { return nil }

        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescription: desc,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer
        )

        guard createStatus == noErr, let sb = sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0,
           let rawDict = CFArrayGetValueAtIndex(attachments, 0)
        {
            let dict = unsafeBitCast(rawDict, to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        return sb
    }

    private func drawSubtitleContent(
        translated: String,
        original: String?,
        in rect: CGRect,
        style: PiPStyleSettings
    ) {
        let horizontalPadding: CGFloat = max(20, rect.width * 0.04)
        let verticalPadding: CGFloat = max(16, rect.height * 0.06)
        var availableRect = rect.insetBy(dx: horizontalPadding, dy: verticalPadding)

        // Optional single-line original OCR text header in bilingual mode
        if let original, !original.isEmpty {
            let singleLineOriginal = original.replacingOccurrences(of: "\n", with: " ")
            let origStyle = NSMutableParagraphStyle()
            origStyle.alignment = .center
            origStyle.lineBreakMode = .byTruncatingTail

            let origFont = UIFont.systemFont(ofSize: max(15, CGFloat(style.maxFontSize) * 0.52), weight: .regular)
            let origAttrs: [NSAttributedString.Key: Any] = [
                .font: origFont,
                .foregroundColor: style.theme.secondaryTextColor,
                .paragraphStyle: origStyle
            ]

            let origHeight = ceil(origFont.lineHeight) + 6
            let origRect = CGRect(
                x: availableRect.minX,
                y: availableRect.minY,
                width: availableRect.width,
                height: origHeight
            )
            (singleLineOriginal as NSString).draw(
                with: origRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: origAttrs,
                context: nil
            )

            availableRect = CGRect(
                x: availableRect.minX,
                y: origRect.maxY + 6,
                width: availableRect.width,
                height: max(20, availableRect.height - origHeight - 6)
            )
        }

        // Dynamically scale translated text font down so longer dialogue never clips off-screen
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.lineSpacing = 4

        let maxSize = CGFloat(style.maxFontSize)
        let minSize: CGFloat = 15
        var chosenFont = UIFont.systemFont(ofSize: minSize, weight: .semibold)
        var measuredHeight = availableRect.height

        var candidateSize = maxSize
        while candidateSize >= minSize {
            let font = UIFont.systemFont(ofSize: candidateSize, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .paragraphStyle: paragraphStyle
            ]
            let bounding = (translated as NSString).boundingRect(
                with: CGSize(width: availableRect.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs,
                context: nil
            )
            chosenFont = font
            measuredHeight = ceil(bounding.height)
            if measuredHeight <= availableRect.height {
                break
            }
            candidateSize -= 2
        }

        let finalAttrs: [NSAttributedString.Key: Any] = [
            .font: chosenFont,
            .foregroundColor: style.theme.primaryTextColor,
            .paragraphStyle: paragraphStyle
        ]

        let drawHeight = min(measuredHeight, availableRect.height)
        let yOffset = availableRect.minY + max(0, (availableRect.height - drawHeight) / 2.0)
        let drawRect = CGRect(
            x: availableRect.minX,
            y: yOffset,
            width: availableRect.width,
            height: drawHeight
        )

        (translated as NSString).draw(
            with: drawRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
            attributes: finalAttrs,
            context: nil
        )
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        let updatedSize = CGSize(
            width: CGFloat(newRenderSize.width),
            height: CGFloat(newRenderSize.height)
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.liveRenderSize = updatedSize
            if self.isPiPActive {
                self.rerenderCurrentContent()
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension PiPManager: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = true
            self?.lastErrorMessage = nil
            self?.startKeepAliveTimer()
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: any Error
    ) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = false
            self?.lastErrorMessage = "小窗開啟失敗：\(error.localizedDescription)"
            self?.stopKeepAliveTimer()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = false
            self?.stopKeepAliveTimer()
        }
    }
}
