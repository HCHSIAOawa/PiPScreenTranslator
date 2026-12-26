import ReplayKit
import SwiftUI
import UIKit

/// Wraps Apple's `RPSystemBroadcastPickerView` bound to the dynamically resolved
/// Broadcast Upload Extension bundle identifier, supporting both direct icon taps
/// and programmatic trigger from a parent SwiftUI card.
struct BroadcastPickerView: UIViewRepresentable {
    let preferredExtension: String
    @Binding var triggerToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> BroadcastPickerContainerView {
        let container = BroadcastPickerContainerView(preferredExtension: preferredExtension)
        context.coordinator.lastTriggerToken = triggerToken
        return container
    }

    func updateUIView(_ uiView: BroadcastPickerContainerView, context: Context) {
        uiView.updatePreferredExtension(preferredExtension)
        if context.coordinator.lastTriggerToken != triggerToken {
            context.coordinator.lastTriggerToken = triggerToken
            uiView.triggerBroadcastPicker()
        }
    }

    final class Coordinator {
        var lastTriggerToken: Int = 0
    }
}

final class BroadcastPickerContainerView: UIView {
    private let pickerView: RPSystemBroadcastPickerView

    init(preferredExtension: String) {
        self.pickerView = RPSystemBroadcastPickerView(frame: .zero)
        super.init(frame: .zero)

        pickerView.preferredExtension = preferredExtension
        pickerView.showsMicrophoneButton = false
        pickerView.tintColor = .white
        addSubview(pickerView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updatePreferredExtension(_ identifier: String) {
        if pickerView.preferredExtension != identifier {
            pickerView.preferredExtension = identifier
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pickerView.frame = bounds
        for subview in pickerView.subviews {
            if let button = subview as? UIButton {
                button.frame = pickerView.bounds
                button.imageView?.contentMode = .scaleAspectFit
            }
        }
    }

    func triggerBroadcastPicker() {
        for subview in pickerView.subviews {
            if let button = subview as? UIButton {
                button.sendActions(for: .touchUpInside)
                return
            }
        }
    }
}
