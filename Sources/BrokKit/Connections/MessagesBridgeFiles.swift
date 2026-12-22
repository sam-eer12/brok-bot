import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Owns private, short-lived copies of PDFs and images for the Messages bridge.
public actor MessagesBridgeFiles {
  public struct File: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let size: Int
    public let digest: String
  }

  private struct Entry {
    let file: File
    let chatGUID: String
    let folder: URL
    let expires: Date
  }

  private let root: URL
  private var files: [UUID: Entry] = [:]

  public init(attachmentRoot: URL = TurnAttachments.root()) {
    root = attachmentRoot.appendingPathComponent("messages-bridge", isDirectory: true)
  }

  /// Stages a file explicitly chosen in Brok. File paths from Messages must use the confined overload.
  public func stage(choice: URL, for consent: MessagesBridge, now: Date = Date()) throws -> File {
    let name = choice.lastPathComponent
    let limit = TurnAttachments.limit(forName: name)
    let bytes = SafeFileRead.regularFile(choice.path, limit: limit + 1)
    return try stage(bytes, name: name, limit: limit, for: consent, now: now)
  }

  /// Reads an admitted attachment only from within the Messages attachments directory.
  /// An opted-in self-chat and a matching declared size are required.
  public func stage(
    inbound relativePath: String, beneath attachments: URL, declaredSize: Int64,
    for consent: MessagesBridge, now: Date = Date()
  ) throws -> File {
    guard consent.acceptInboundAttachments else {
      throw BrokError.invalid("Receiving files from Messages is turned off.")
    }
    let name = String(relativePath.split(separator: "/").last ?? "")
    let limit = TurnAttachments.limit(forName: name)
    guard declaredSize > 0, declaredSize <= limit,
          let data = SafeFileRead.regularFile(relativePath, beneath: attachments, limit: limit + 1),
          declaredSize == data.count else {
      throw BrokError.invalid("Brok could not verify the Messages attachment.")
    }
    return try stage(data, name: name, limit: limit, for: consent, now: now)
  }

  /// Resolves only the exact bytes last staged for this chat. The caller rechecks at use time.
  public func verifiedURL(_ id: UUID, for consent: MessagesBridge, now: Date = Date()) -> URL? {
    expire(now)
    guard let entry = files[id], entry.chatGUID == consent.chatGUID else { return nil }
    let url = entry.folder.appendingPathComponent(entry.file.name)
    let relative = entry.folder.lastPathComponent + "/" + entry.file.name
    guard let bytes = SafeFileRead.regularFile(relative, beneath: root, limit: entry.file.size + 1),
          bytes.count == entry.file.size, TurnAttachments.digest(bytes) == entry.file.digest
    else {
      discard(id)
      return nil
    }
    return url
  }

  public func discard(_ id: UUID) {
    guard let entry = files.removeValue(forKey: id),
          let directory = try? openStagingRoot(create: false) else { return }
    defer { close(directory) }
    let name = entry.folder.lastPathComponent
    let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if child >= 0 {
      _ = unlinkat(child, entry.file.name, 0)
      close(child)
    }
    _ = unlinkat(directory, name, AT_REMOVEDIR)
  }

  public func clear() {
    for id in Array(files.keys) { discard(id) }
  }

  private func expire(_ now: Date) {
    for entry in files.values.filter({ $0.expires <= now }) { discard(entry.file.id) }
  }

  private func stage(_ bytes: Data?, name: String, limit: Int, for consent: MessagesBridge, now: Date) throws -> File {
    expire(now)
    let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
    guard files.count < PageContext.maxDocuments,
          let bytes, !bytes.isEmpty, bytes.count <= limit,
          ["pdf", "png", "jpg", "jpeg"].contains(ext),
          FileKinds.signatureMatches(ext: ext, head: bytes.prefix(1024)) == true
    else { throw BrokError.invalid("Attach a readable PDF, PNG or JPEG within the file size limit.") }

    let fallback = "attachment." + ext
    let cleaned = SafeFileName.clean(name, fallback: fallback)
    let filename = cleaned.utf8.count <= 240 ? cleaned : fallback
    let data: Data
    let storedName: String
    if ext == "pdf" {
      guard bytes.starts(with: "%PDF-".utf8) else { throw BrokError.invalid("This file is not a PDF.") }
      data = bytes
      storedName = filename
    } else {
      data = try Self.cleanPicture(bytes)
      storedName = (filename as NSString).deletingPathExtension + ".jpg"
    }
    let directory = try openStagingRoot(create: true)
    defer { close(directory) }
    let folderName = "turn-" + UUID().uuidString
    guard mkdirat(directory, folderName, 0o700) == 0 else {
      throw BrokError.invalid("Brok could not create a folder for this attachment.")
    }
    let child = openat(directory, folderName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard child >= 0 else {
      _ = unlinkat(directory, folderName, AT_REMOVEDIR)
      throw BrokError.invalid("Brok could not open the attachment folder.")
    }
    defer { close(child) }
    do {
      let fd = openat(child, storedName, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw BrokError.invalid("Brok could not stage this file.") }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      try handle.write(contentsOf: data)
      try handle.close()
      let file = File(id: UUID(), name: storedName, size: data.count, digest: TurnAttachments.digest(data))
      let folder = root.appendingPathComponent(folderName, isDirectory: true)
      files[file.id] = Entry(file: file, chatGUID: consent.chatGUID, folder: folder, expires: now.addingTimeInterval(3600))
      return file
    } catch {
      _ = unlinkat(child, storedName, 0)
      _ = unlinkat(directory, folderName, AT_REMOVEDIR)
      throw error
    }
  }

  private func openStagingRoot(create: Bool) throws -> Int32 {
    if create {
      try FileManager.default.createDirectory(
        at: root.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard mkdir(root.path, 0o700) == 0 || errno == EEXIST else {
        throw BrokError.invalid("Brok could not create private Messages staging.")
      }
    }
    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    var info = stat()
    guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
      if fd >= 0 { close(fd) }
      throw BrokError.invalid("Brok could not open private Messages staging.")
    }
    return fd
  }

  /// Encoding the decoded pixels removes original EXIF metadata and bounds the result.
  private static func cleanPicture(_ bytes: Data) throws -> Data {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1600,
    ]
    let cleaned = NSMutableData()
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let destination = CGImageDestinationCreateWithData(cleaned, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw BrokError.invalid("Brok could not read this picture.") }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw BrokError.invalid("Brok could not save this picture.") }
    return cleaned as Data
  }
}
