import Darwin

struct Viewer {
    var fd: Int32 = -1
    var attached = false
    var frame = [UInt8](repeating: 0, count: 4)
    var used: Int32 = 0
}

guard start_fixture() == 0 else { exit(1) }
var viewers = Array(repeating: Viewer(), count: 4)
var controller: Int?
var output = [UInt8](repeating: 0, count: 4096)

@MainActor func detach(_ slot: Int) {
    close_fd(viewers[slot].fd)
    viewers[slot] = Viewer()
    if controller == slot { controller = nil }
}

while true {
    let fds = [listener_fd(), pty_fd()] + viewers.map(\.fd)
    let index = Int(next_ready(fds, Int32(fds.count)))
    if index == 0 {
        let fd = accept_viewer()
        guard fd >= 0 else { continue }
        if let slot = viewers.firstIndex(where: { $0.fd < 0 }) { viewers[slot].fd = fd }
        else { close_fd(fd) }
    } else if index == 1 {
        let n = read_output(&output, Int32(output.count))
        if n <= 0 { break }
        for i in viewers.indices where viewers[i].attached {
            if send_bytes(viewers[i].fd, output, n) == 0 { detach(i) }
        }
    } else if index >= 2 {
        let i = index - 2
        var v = viewers[i]
        v.used = read_frame(v.fd, &v.frame, v.used)
        if v.used < 0 { detach(i); continue }
        if v.used == 4 {
            let f = v.frame
            guard f[0] == 1 else { detach(i); continue }
            switch (v.attached, f[1]) {
            case (false, 65):
                guard send_snapshot(v.fd) != 0 else { detach(i); continue }
                v.attached = true
            case (true, 71):
                if controller == nil { controller = i }
            case (true, 82):
                if controller == i { _ = resize_grid(Int32(f[2]), Int32(f[3])) }
            case (true, 75):
                _ = send_key(f[2])
            default: detach(i); continue
            }
            v.used = 0
        }
        viewers[i] = v
    } else { break }
}
_ = finish_session()
