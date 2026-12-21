import Foundation
import ImageIO
import TamokClient
import TamokProtocol
import UIKit
import UniformTypeIdentifiers

/// A file attached in the composer, not uploaded yet. Photos are JPEG by the time they get here.
struct PendingAttachment: Identifiable, Equatable {
  let id: UUID
  var name: String
  var data: Data
  var isImage: Bool
  /// Where Send saves it in the session's folder, relative to that folder; nil keeps it in the host's own folder.
  var repositoryPath: String?
  /// The session's folder when the user chose to save it there. The host refuses the save once the session is in
  /// another folder.
  var repositoryTarget: RepositoryAttachmentTarget?
  /// Set once the host has the file (SessionDetailModel+Uploads.swift).
  var stored: StoredUpload?
  var repositoryFolder: String? {
    repositoryTarget?.folder
  }

  init(
    id: UUID = UUID(), name: String, data: Data, isImage: Bool,
    repositoryPath: String? = nil, repositoryTarget: RepositoryAttachmentTarget? = nil
  ) {
    self.id = id
    self.name = name
    self.data = data
    self.isImage = isImage
    self.repositoryPath = repositoryPath
    self.repositoryTarget = repositoryTarget
  }

  /// Where Send saves it, in full: the session's folder and the path in it. Shown under the chips before Send.
  var repositoryDestination: String? {
    guard let repositoryPath, let repositoryFolder else { return nil }
    return repositoryFolder + "/" + repositoryPath
  }

  /// The path the composer proposes and shows: `attachments/<name>`.
  var proposedRepositoryPath: String {
    "attachments/" + name.replacingOccurrences(of: "/", with: "-")
  }

  var thumbnail: Data? {
    SessionDetailModel.downscaledPhotoJPEGSync(
      from: data, maxPixelSize: FilePreviewCache.thumbnailPixels, quality: 0.8
    )
  }

  func payload(path: String) -> FilePayload {
    let type = UTType(filenameExtension: (name as NSString).pathExtension)
    let kind: FileKind = if isImage {
      .image
    } else if type == .pdf {
      .pdf
    } else if ["md", "markdown"].contains((name as NSString).pathExtension.lowercased()) {
      .markdown
    } else {
      .text
    }
    return FilePayload(
      path: path,
      name: name,
      kind: kind,
      contentType: type?.preferredMIMEType ?? "text/plain",
      data: kind == .text || kind == .markdown ? data.prefix(WireLimits.maxTextPreviewBytes) : data,
      truncated: (kind == .text || kind == .markdown) && data.count > WireLimits.maxTextPreviewBytes
    )
  }
}

/// Attachments (TAM-25): picked files wait in the composer; Send uploads them one by one and then sends the text
/// with their paths, all from that one tap. Nothing is uploaded before it.
extension SessionDetailModel {
  func openPreview(_ reference: FileReference) {
    localPreview = outbox.lazy.compactMap { $0.localFiles[reference.path] }.first?.payload(path: reference.path)
    openFile = reference
  }

  /// Adds a file, unless it is too large or the message already has the most files it can carry.
  func attach(name: String, data: Data) {
    guard attachments.count < WireLimits.maxAttachmentsPerMessage else {
      errorMessage = "A message can carry at most \(WireLimits.maxAttachmentsPerMessage) files."
      return
    }
    guard !data.isEmpty, data.count <= WireLimits.maxAttachmentBytes else {
      errorMessage = AttachmentRules.tooLargeMessage
      return
    }
    let prepared = Self.prepared(name: name, data: data)
    errorMessage = nil
    attachments.append(prepared)
  }

  func removeAttachment(_ id: UUID) {
    attachments.removeAll { $0.id == id }
  }

  /// Whether this session's host can save an attachment in the session's folder.
  var canSaveAttachmentsInRepository: Bool {
    session?.repositoryAttachmentTarget != nil
  }

  /// "Save in the repository" on one chip: the chip then shows the exact path; a second tap keeps it on the host.
  func toggleRepository(_ id: UUID) {
    guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
    attachments[index].stored?.inRepository = nil
    if attachments[index].repositoryTarget != nil {
      attachments[index].repositoryPath = nil
      attachments[index].repositoryTarget = nil
    } else if canSaveAttachmentsInRepository, let target = session?.repositoryAttachmentTarget,
              target.folder == session?.cwd
    {
      attachments[index].repositoryPath = attachments[index].proposedRepositoryPath
      attachments[index].repositoryTarget = target
    }
  }

  nonisolated static let maxPhotoLongestSide: CGFloat = 2048
  nonisolated static let photoCompressionQuality: CGFloat = 0.82

  /// Downscales oversized image bytes off the main actor with ImageIO (`CGImageSourceCreateThumbnailAtIndex`),
  /// preserving aspect ratio and EXIF orientation without decoding a full-resolution bitmap into memory.
  @concurrent
  nonisolated static func downscaledPhotoJPEG(
    from data: Data,
    maxPixelSize: Int = Int(maxPhotoLongestSide),
    quality: CGFloat = photoCompressionQuality
  ) async -> Data? {
    downscaledPhotoJPEGSync(from: data, maxPixelSize: maxPixelSize, quality: quality)
  }

  /// Synchronous ImageIO thumbnail downscale and JPEG encode; safe to call from any isolation domain.
  nonisolated static func downscaledPhotoJPEGSync(
    from data: Data,
    maxPixelSize: Int = Int(maxPhotoLongestSide),
    quality: CGFloat = photoCompressionQuality
  ) -> Data? {
    let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
      return nil
    }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
    let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
    let longestSide = max(width, height)
    let targetMax = longestSide > 0 ? min(longestSide, maxPixelSize) : maxPixelSize
    let thumbnailOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: false,
      kCGImageSourceThumbnailMaxPixelSize: targetMax,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
      return nil
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
    ) else {
      return nil
    }
    let encodeOptions: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    CGImageDestinationAddImage(destination, cgImage, encodeOptions as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return output as Data
  }

  /// Downscales oversized photos to at most `maxPhotoLongestSide` px on the longest side (preserving aspect ratio
  /// and EXIF orientation) and encodes as JPEG. Smaller images keep their original dimensions.
  static func encodedPhotoJPEG(_ image: UIImage) -> Data? {
    let pixelWidth = image.size.width * image.scale
    let pixelHeight = image.size.height * image.scale
    let longestSide = max(pixelWidth, pixelHeight)
    guard pixelWidth > 0, pixelHeight > 0, longestSide > maxPhotoLongestSide else {
      return image.jpegData(compressionQuality: photoCompressionQuality)
    }
    let ratio = maxPhotoLongestSide / longestSide
    let targetSize = CGSize(
      width: max(1, (pixelWidth * ratio).rounded()),
      height: max(1, (pixelHeight * ratio).rounded())
    )
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
    let resized = renderer.image { _ in
      image.draw(in: CGRect(origin: .zero, size: targetSize))
    }
    return resized.jpegData(compressionQuality: photoCompressionQuality)
  }

  /// HEIC photos become JPEG (agents cannot read HEIC); other files are sent as they are.
  static func prepared(name: String, data: Data) -> PendingAttachment {
    let ext = (name as NSString).pathExtension.lowercased()
    let imageExtensions = ["jpg", "jpeg", "png", "gif", "webp"]
    if ["heic", "heif"].contains(ext), let jpeg = Self.downscaledPhotoJPEGSync(from: data) {
      let stem = (name as NSString).deletingPathExtension
      return PendingAttachment(name: stem + ".jpg", data: jpeg, isImage: true)
    }
    return PendingAttachment(name: name, data: data, isImage: imageExtensions.contains(ext))
  }

  /// A photo from the library or the camera, downscaled if oversized and encoded as JPEG.
  func attachPhoto(_ image: UIImage, name: String) {
    guard let jpeg = Self.encodedPhotoJPEG(image) else {
      errorMessage = "That photo could not be read."
      return
    }
    attach(name: name, data: jpeg)
  }
}
