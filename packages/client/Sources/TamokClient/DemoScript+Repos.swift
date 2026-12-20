import Foundation
import TamokProtocol

/// The demo host's repo catalog (TAM-22): the three repos its sessions run in, with worktrees, one idle repo with
/// two worktrees and one idle folder. Fictional paths only. `webshop` has a logo; the rest get monograms.
nonisolated extension DemoScript {
  static func repoCatalog(at now: Date) -> RepoCatalog {
    func worktree(_ path: String, _ branch: String?, main: Bool = false) -> WorktreeEntry {
      WorktreeEntry(path: path, branch: branch, isMain: main)
    }
    return RepoCatalog(repos: [
      RepoEntry(
        id: "/Users/demo/dev/webshop", name: "webshop", kind: .git,
        worktrees: [
          worktree("/Users/demo/dev/webshop", "main", main: true),
          worktree("/Users/demo/.supacode/repos/webshop/checkout-v2", "feat/checkout-v2"),
        ],
        lastSeenAt: now.addingTimeInterval(-40),
        logo: RepoLogoInfo(hash: HostStore.logoHash(demoLogo), contentType: "image/png", byteCount: demoLogo.count)
      ),
      RepoEntry(
        id: "/Users/demo/dev/api", name: "api", kind: .git,
        worktrees: [
          worktree("/Users/demo/dev/api", "refactor/parser", main: true),
          worktree("/Users/demo/dev/api/.worktrees/cache", "feat/cache"),
        ],
        lastSeenAt: now.addingTimeInterval(-5)
      ),
      RepoEntry(
        id: "/Users/demo/dev/docs", name: "docs", kind: .git,
        worktrees: [worktree("/Users/demo/dev/docs", "main", main: true)],
        lastSeenAt: now.addingTimeInterval(-7200)
      ),
      RepoEntry(
        id: "/Users/demo/dev/infra", name: "infra", kind: .git,
        worktrees: [
          worktree("/Users/demo/dev/infra", "main", main: true),
          worktree("/Users/demo/.supacode/repos/infra/k8s-upgrade", "chore/k8s-upgrade"),
        ],
        lastSeenAt: now.addingTimeInterval(-2 * 86400)
      ),
      RepoEntry(
        id: "/Users/demo/Documents/Notes", name: "Notes", kind: .folder, lastSeenAt: now.addingTimeInterval(-86400)
      ),
    ], asOf: now)
  }

  /// A 32×32 PNG (a shopping cart on aurora green), invented for the demo.
  static let demoLogo = Data(base64Encoded: """
  iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAB1klEQVR42sXXCy+XYRgG8Ou7qIRyKOccUlRyiqh8BTmEdFB0oCin\
  kkPO58RoaGhqYdQwtNRiqdF8kMv7WLZ3bf/H87a/97m+wO9+Dve93XCpSYNLbRoO1F3Fwfp0HGrIoGtjJg83ZdGt+RrdWrPp3pZD\
  j/ZcHum8zqNdefTsvkGvnpv07r1F79e36dOXz2P9d3h84C59Bwvo96aQ/kP3GDB8nwEjDxj49iGDRosYPFbME+OPEPLuMUInShD2\
  vhR24zRw7uJhH55AB04Dp8DDPz6FLpwGzpOTZdCJM2KqnNCJn5quIHTip2cqCZ145GyVUYBGPPLTM0KGOyuO8KjPzwnZyZ0VR/iZ\
  uWpCdu3OiiP87PwLQvXN9wM/t1BDqH44EasfTkSGRy/WEqq/XcTqbxeR4eeX6gjVVhOx2mo7BUjwmOV6owDFPhex2uciMjzmy0tC\
  dcj8b2R47NcGYr8m3F4nF3jcSiOhE4//1kRYxWUTzhwVPOF7M2H15LIhY44KfuFHC2H12s3599rNUcETV1sJu9/cjCettRkFaMST\
  frYTOvGL6x2ETjz5VyehE0/53UX83dW04Jc2umFeFG3HL2/2AOZF0W78yp9XMOMQu5qdeOpWL7YBye15j9/BltoAAAAASUVORK5C\
  YII=
  """) ?? Data()
}

extension DemoHost {
  /// Answers `readRepoLogo` like the host: the logo, then one `writeResult`; repos without one get an error.
  func handleReadRepoLogo(requestId: String, repoId: String) async {
    guard repoId == "/Users/demo/dev/webshop" else {
      await emit(.writeResult(requestId: requestId, error: WireError(code: .notSupported, message: "No logo")))
      return
    }
    let logo = DemoScript.demoLogo
    await emit(.repoLogo(RepoLogo(
      repoId: repoId, hash: HostStore.logoHash(logo), contentType: "image/png", data: logo
    )))
    await emit(.writeResult(requestId: requestId, error: nil))
  }
}
