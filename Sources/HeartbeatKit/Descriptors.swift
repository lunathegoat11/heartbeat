import Darwin
import Foundation

/// A TCP or UDP port a process is listening on.
public struct ListeningSocket: Sendable, Equatable, Hashable {
    public var proto: String
    public var port: UInt16
    /// True when only this Mac can connect (bound to 127.0.0.1 or ::1).
    public var localOnly: Bool
}

/// What one process has open: files, listening ports and live connections.
public struct DescriptorInfo: Sendable {
    public var files: [String] = []
    public var listening: [ListeningSocket] = []
    public var connections = 0
}

public enum Descriptors {
    /// Reads a process's open descriptors. Returns nil when macOS won't let us look.
    public static func read(_ pid: Int32, files wantFiles: Bool = true) -> DescriptorInfo? {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return nil }
        let capacity = Int(bytes) / MemoryLayout<proc_fdinfo>.size + 16
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let used = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return nil }
        let count = Int(used) / MemoryLayout<proc_fdinfo>.size

        var info = DescriptorInfo()
        var files = Set<String>()
        var sockets = Set<ListeningSocket>()
        for fd in fds.prefix(count) {
            switch Int32(fd.proc_fdtype) {
            case PROX_FDTYPE_VNODE where wantFiles:
                var vnode = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                if proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, size) == size {
                    let path = ProcessSampler.string(fromTuple: vnode.pvip.vip_path)
                    if !path.isEmpty && path != "/dev/null" { files.insert(path) }
                }
            case PROX_FDTYPE_SOCKET:
                var socket = socket_fdinfo()
                let size = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size else { continue }
                let psi = socket.psi
                if psi.soi_kind == SOCKINFO_TCP {
                    let tcp = psi.soi_proto.pri_tcp
                    if tcp.tcpsi_state == TSI_S_LISTEN {
                        let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
                        sockets.insert(ListeningSocket(proto: "TCP", port: port, localOnly: isLoopback(tcp.tcpsi_ini)))
                    } else if tcp.tcpsi_state == TSI_S_ESTABLISHED {
                        info.connections += 1
                    }
                } else if psi.soi_kind == SOCKINFO_IN && psi.soi_protocol == IPPROTO_UDP {
                    let inet = psi.soi_proto.pri_in
                    let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: inet.insi_lport))
                    if port > 0 { sockets.insert(ListeningSocket(proto: "UDP", port: port, localOnly: isLoopback(inet))) }
                }
            default:
                break
            }
        }
        info.files = files.sorted()
        info.listening = sockets.sorted { ($0.port, $0.proto) < ($1.port, $1.proto) }
        return info
    }

    private static func isLoopback(_ inet: in_sockinfo) -> Bool {
        var address = inet.insi_laddr
        if inet.insi_vflag & UInt8(INI_IPV4) != 0 {
            return UInt32(bigEndian: address.ina_46.i46a_addr4.s_addr) >> 24 == 127
        }
        return withUnsafeBytes(of: &address.ina_6) { bytes in
            bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
        }
    }
}
