import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct FollowBottomKeyboardTests {
  @Test func keyboardResizeDuringAGestureKeepsFollowing() {
    var follow = FollowBottom()
    follow.userScrolling(true)
    follow.scrolled(distanceFromBottom: 300, layoutChanged: true)
    #expect(follow.isFollowing)
    // A subsequent scroll with stable layout is the user's own movement.
    follow.scrolled(distanceFromBottom: 300)
    #expect(!follow.isFollowing)
  }

  @Test func keyboardResizeDoesNotResumeAReaderWhoScrolledUp() {
    var follow = FollowBottom()
    follow.userScrolling(true)
    follow.scrolled(distanceFromBottom: 300)
    follow.scrolled(distanceFromBottom: 0, layoutChanged: true)
    #expect(!follow.isFollowing)
    follow.userScrolling(false)
    follow.scrolled(distanceFromBottom: 0)
    #expect(!follow.isFollowing)
  }
}
