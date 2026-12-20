import Foundation
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct FilePreviewErrorTests {
  @Test func previewErrorsDescribeTheFile() {
    for (reason, label) in [
      (FilePreviewRefusal.outsideFolders, "Outside this session's folders"),
      (.notFound, "File not found"),
      (.tooLarge, "Too large"),
      (.sensitive, "This file is protected"),
      (.notRegular, "Not a regular file"),
      (.fileType, "This file type cannot be previewed"),
    ] {
      #expect(ConnectionError.server(WireError(preview: reason)).filePreviewMessage == label)
    }
    #expect(ConnectionError.server(.init(code: .notSupported, message: "unknown frame")).filePreviewMessage
      == "This host does not support file previews. Update the host.")
    #expect(ConnectionError.server(.init(code: .notSupported, message: "That file does not exist on the Mac."))
      .filePreviewMessage == "File not found")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct FilePreviewCacheTests {
  @Test func evictsLeastRecentlyUsedEntriesWhenOverEntryCap() async {
    #expect(FilePreviewCache.maxThumbnailEntries == 64)
    #expect(FilePreviewCache.maxThumbnailBytes == 8 * 1024 * 1024)

    let cache = FilePreviewCache(sessionId: "s1", client: nil, maxEntries: 3, maxBytes: 1024)
    cache.rememberUploadedThumbnail(Data([1]), path: "/a.png")
    cache.rememberUploadedThumbnail(Data([2]), path: "/b.png")
    cache.rememberUploadedThumbnail(Data([3]), path: "/c.png")
    // Refresh /a.png so /b.png becomes least recently used.
    await cache.loadThumbnail("/a.png")
    cache.rememberUploadedThumbnail(Data([4]), path: "/d.png")

    #expect(cache.thumbnails.count == 3)
    #expect(cache.thumbnails["/b.png"] == nil)
    #expect(cache.thumbnails["/a.png"] == .loaded(Data([1])))
    #expect(cache.thumbnails["/c.png"] == .loaded(Data([3])))
    #expect(cache.thumbnails["/d.png"] == .loaded(Data([4])))
  }

  @Test func evictsOldestEntriesWhenOverByteCap() {
    let cache = FilePreviewCache(sessionId: "s1", client: nil, maxEntries: 10, maxBytes: 100)
    cache.rememberUploadedThumbnail(Data(repeating: 1, count: 60), path: "/first.png")
    cache.rememberUploadedThumbnail(Data(repeating: 2, count: 60), path: "/second.png")

    #expect(cache.thumbnails["/first.png"] == nil)
    #expect(cache.thumbnails["/second.png"] == .loaded(Data(repeating: 2, count: 60)))
  }
}
