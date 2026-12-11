import Darwin
import Foundation

// MARK: - Docker

public struct Container: Sendable, Identifiable, Decodable {
    public struct Port: Sendable, Decodable, Hashable {
        public var PrivatePort: Int
        public var PublicPort: Int?
        public var `Type`: String
    }

    public var Id: String
    public var Names: [String]
    public var Image: String
    public var State: String
    public var Status: String
    public var Ports: [Port]
    public var Labels: [String: String]?

    public var id: String { Id }
    public var name: String { Names.first.map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 } ?? String(Id.prefix(12)) }
    public var isRunning: Bool { State == "running" }
    /// The Compose project it belongs to, if any.
    public var project: String? { Labels?["com.docker.compose.project"] }
    public var publishedPorts: [Int] { Array(Set(Ports.compactMap(\.PublicPort))).sorted() }
}

public enum DockerError: Error, LocalizedError {
    case notRunning, failed(String)
    public var errorDescription: String? {
        switch self {
        case .notRunning: "Docker isn't running."
        case .failed(let message): message
        }
    }
}

/// Talks to the local Docker Engine over its Unix socket. Works with Docker Desktop, OrbStack, Colima and Rancher.
public enum Docker {
    static var socketCandidates: [String] {
        let home = NSHomeDirectory()
        return ["\(home)/.docker/run/docker.sock", "\(home)/.orbstack/run/docker.sock",
                "\(home)/.colima/default/docker.sock", "\(home)/.rd/docker.sock", "/var/run/docker.sock"]
    }

    public static var socketPath: String? {
        socketCandidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    public static func containers() throws -> [Container] {
        let body = try request("GET", "/containers/json?all=1")
        return try JSONDecoder().decode([Container].self, from: body)
    }

    public enum Action: String, Sendable { case start, stop, restart }

    public static func perform(_ action: Action, on id: String) throws {
        guard id.allSatisfy({ $0.isHexDigit }) else { throw DockerError.failed("Bad container id") }
        _ = try request("POST", "/containers/\(id)/\(action.rawValue)")
    }

    /// A minimal HTTP/1.0 client, so the connection closes and the body needs no unchunking.
    static func request(_ method: String, _ path: String) throws -> Data {
        guard let socketPath else { throw DockerError.notRunning }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DockerError.notRunning }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw DockerError.notRunning }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: pathBytes)
            buffer[pathBytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw DockerError.notRunning }

        let message = "\(method) \(path) HTTP/1.0\r\nHost: docker\r\nContent-Length: 0\r\n\r\n"
        let sent = message.utf8CString.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count - 1) }
        guard sent > 0 else { throw DockerError.notRunning }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            response.append(buffer, count: count)
            if response.count > 32_000_000 { break }
        }
        guard let split = response.range(of: Data("\r\n\r\n".utf8)) else { throw DockerError.failed("No reply from Docker") }
        let header = String(decoding: response[..<split.lowerBound], as: UTF8.self)
        let body = response[split.upperBound...]
        let status = header.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        guard (200..<300).contains(status) || status == 304 else {
            let reason = (try? JSONDecoder().decode([String: String].self, from: Data(body)))?["message"]
            throw DockerError.failed(reason ?? "Docker answered \(status)")
        }
        return Data(body)
    }
}

// MARK: - Homebrew

public struct BrewPackage: Sendable, Identifiable {
    public var name: String
    public var version: String
    public var summary: String
    public var isCask: Bool
    public var outdated: Bool
    public var installedOnRequest: Bool
    public var id: String { (isCask ? "cask:" : "formula:") + name }
}

public struct BrewService: Sendable, Identifiable {
    public var name: String
    public var status: String
    public var id: String { name }
    public var isRunning: Bool { status == "started" || status == "scheduled" }
}

public enum Homebrew {
    public static var executable: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Installed formulae and casks. Reads only local data: no update, no analytics.
    public static func packages() throws -> [BrewPackage] {
        let data = try run(["info", "--json=v2", "--installed"], timeout: 60)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        var result: [BrewPackage] = []
        for formula in json["formulae"] as? [[String: Any]] ?? [] {
            let installed = (formula["installed"] as? [[String: Any]])?.last
            result.append(BrewPackage(
                name: formula["name"] as? String ?? "?",
                version: installed?["version"] as? String ?? "",
                summary: formula["desc"] as? String ?? "",
                isCask: false,
                outdated: formula["outdated"] as? Bool ?? false,
                installedOnRequest: installed?["installed_on_request"] as? Bool ?? true))
        }
        for cask in json["casks"] as? [[String: Any]] ?? [] {
            result.append(BrewPackage(
                name: cask["token"] as? String ?? "?",
                version: cask["installed"] as? String ?? "",
                summary: cask["desc"] as? String ?? (cask["name"] as? [String])?.first ?? "",
                isCask: true,
                outdated: cask["outdated"] as? Bool ?? false,
                installedOnRequest: true))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func services() throws -> [BrewService] {
        let data = try run(["services", "list", "--json"], timeout: 30)
        let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return list.map { BrewService(name: $0["name"] as? String ?? "?", status: $0["status"] as? String ?? "none") }
    }

    public enum ServiceAction: String, Sendable { case start, stop, restart }

    public static func perform(_ action: ServiceAction, service name: String) throws {
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || "-_@.+".contains($0) }) else { return }
        _ = try run(["services", action.rawValue, name], timeout: 60)
    }

    static func run(_ arguments: [String], timeout: TimeInterval) throws -> Data {
        guard let brew = executable else { throw DockerError.failed("Homebrew isn't installed.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: brew)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_ANALYTICS"] = "1"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = DispatchTime.now() + timeout
        DispatchQueue.global().asyncAfter(deadline: deadline) { if process.isRunning { process.terminate() } }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DockerError.failed("brew \(arguments.joined(separator: " ")) failed") }
        return data
    }
}
