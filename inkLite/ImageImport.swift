import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import UIKit

/// Helpers for bringing a photo into a notebook page.
///
/// The photo library is handled by PhotosPicker in NotebookView; taking a
/// new photo needs the camera interface and its permission.
enum ImageImporter {
    /// Whether this device can take a photo at all.
    static var isCameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    /// Asks for camera access, returning false when it is denied or
    /// restricted.
    static func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true

        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)

        default:
            return false
        }
    }

    /// JPEG data for a camera capture.
    ///
    /// The full capture size is kept, so quality is preserved; only the
    /// orientation is baked in, so the stored file needs no extra metadata.
    static func jpegData(
        from image: UIImage,
        quality: CGFloat = 0.95
    ) -> Data? {
        normalized(image).jpegData(compressionQuality: quality)
    }

    private static func normalized(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else {
            return image
        }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        format.opaque = false

        return UIGraphicsImageRenderer(
            size: image.size,
            format: format
        ).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}

/// A camera capture sheet.
///
/// PhotosPicker alone covers only the photo library, so the camera needs
/// this system interface.
struct CameraPicker: UIViewControllerRepresentable {
    /// Called with the captured photo, or nil when the sheet is cancelled.
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(
        context: Context
    ) -> UIImagePickerController {
        let controller = UIImagePickerController()

        controller.sourceType = .camera
        controller.mediaTypes = [UTType.image.identifier]
        controller.allowsEditing = false
        controller.delegate = context.coordinator

        return controller
    }

    func updateUIViewController(
        _ controller: UIImagePickerController,
        context: Context
    ) {
        // The camera session is configured once.
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor
    final class Coordinator: NSObject,
                             UIImagePickerControllerDelegate,
                             UINavigationControllerDelegate {

        private let parent: CameraPicker

        init(_ parent: CameraPicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [
                UIImagePickerController.InfoKey: Any
            ]
        ) {
            parent.onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(
            _ picker: UIImagePickerController
        ) {
            parent.onFinish(nil)
        }
    }
}
