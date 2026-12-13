/// What New Project and Change Environment both fill in: the repositories, each with the folder it is cloned to, and each
/// workspace's size; the server's refusal of a field under it, and a refusal that names none over the sheet's foot. Each edit lets
/// go of what was refused of the field it edits, and of the refusal over the foot. The sheets only draw this and send the person's
/// edits here.
public struct RepositoriesAndSize: Equatable, Sendable {
    public enum Size: String, CaseIterable, Sendable {
        case small = "Small", medium = "Medium", large = "Large", custom = "Custom"

        /// The preset's cores, memory and disk; none for Custom, which the person types.
        public var preset: Resources? {
            switch self {
            case .small: Resources(cores: 2, memory: 4, disk: 30)
            case .medium: Resources(cores: 4, memory: 8, disk: 50)
            case .large: Resources(cores: 8, memory: 16, disk: 100)
            case .custom: nil
            }
        }
    }

    /// A size in the app's words: cores, and memory and disk in GB.
    public struct Resources: Equatable, Sendable {
        public let cores: Int
        public let memory: Int
        public let disk: Int

        public init(cores: Int, memory: Int, disk: Int) {
            self.cores = cores
            self.memory = memory
            self.disk = disk
        }
    }

    /// One of Custom's three fields.
    public enum Part: CaseIterable, Sendable {
        case cores, memory, disk
    }

    public struct Repo: Equatable, Sendable {
        public fileprivate(set) var url = ""
        public fileprivate(set) var path = ""
        /// The person typed the path, or it was read: it no longer follows the URL.
        fileprivate var pathTyped = false
    }

    /// The server's refusal of a field: its sentence, and what to do.
    public struct Refused: Equatable, Sendable {
        public let said: String
        public let remedy: String?

        public init(said: String, remedy: String?) {
            self.said = said
            self.remedy = remedy
        }
    }

    /// Where every repository's folder is, which its path field shows before the folder.
    public static let folder = "~/workspace/"

    public private(set) var repos = [Repo()]
    public private(set) var size = Size.medium
    /// Custom's fields as typed, digits only, starting at the size chosen before.
    public private(set) var custom: [Part: String] = [.cores: "4", .memory: "8", .disk: "50"]
    /// The server's refusals of repositories' URLs and paths, by row, each said under its field until that row is edited, or any
    /// row removed.
    public internal(set) var urlsRefused: [Int: Refused] = [:]
    public internal(set) var pathsRefused: [Int: Refused] = [:]
    /// The server's refusals of Custom's fields, each said under its field until the size is edited.
    public internal(set) var customRefused: [Part: Refused] = [:]
    /// A refusal that names no field of the sheet, said over its foot, a line each, until an edit.
    public internal(set) var refused: [String] = []

    public init() {}

    /// The repositories and size an Environment holds: each repository with its folder, kept as it is; the preset its size is,
    /// or Custom with what of it is said in GB.
    public init(_ repositories: [ChannelEnvironment.Repository], computer: ChannelEnvironment.Computer?) {
        repos = repositories.map { Repo(url: $0.url, path: $0.path, pathTyped: true) }
        guard let computer else { return }
        let memory = ChannelEnvironment.Computer.gigabytes(computer.memory), disk = ChannelEnvironment.Computer.gigabytes(computer.disk)
        custom = [.cores: "\(computer.cpu)", .memory: memory.map(String.init) ?? "", .disk: disk.map(String.init) ?? ""]
        let read = memory.flatMap { memory in disk.map { Resources(cores: computer.cpu, memory: memory, disk: $0) } }
        size = Size.allCases.first { $0.preset != nil && $0.preset == read } ?? .custom
    }

    /// Every path typed has a URL to clone into it.
    public var cloneable: Bool {
        !repos.contains { $0.url.trimmingCharacters(in: .whitespaces).isEmpty && !$0.path.isEmpty }
    }

    /// Repository `row`'s URL typed: its path follows the URL's last part, less `.git`, until the person types the path; a path
    /// another row holds gets the first free `-2`, `-3`.
    public mutating func typeURL(_ url: String, row: Int) {
        guard repos.indices.contains(row) else { return }
        repos[row].url = url
        if !repos[row].pathTyped { repos[row].path = free(Self.path(of: url), row: row) }
        (urlsRefused[row], pathsRefused[row], refused) = (nil, nil, [])
    }

    private func free(_ path: String, row: Int) -> String {
        let held = Set(repos.indices.filter { $0 != row }.map { repos[$0].path })
        guard !path.isEmpty, held.contains(path) else { return path }
        var suffix = 2
        while held.contains("\(path)-\(suffix)") { suffix += 1 }
        return "\(path)-\(suffix)"
    }

    public mutating func typePath(_ path: String, row: Int) {
        guard repos.indices.contains(row) else { return }
        repos[row].path = path
        repos[row].pathTyped = true
        (urlsRefused[row], pathsRefused[row], refused) = (nil, nil, [])
    }

    public mutating func addRepo() {
        repos.append(Repo())
    }

    public mutating func removeRepo(_ row: Int) {
        guard repos.indices.contains(row) else { return }
        repos.remove(at: row)
        (urlsRefused, pathsRefused, refused) = ([:], [:], [])
    }

    public mutating func choose(_ size: Size) {
        if size == .custom, let before = self.size.preset { custom = [.cores: "\(before.cores)", .memory: "\(before.memory)", .disk: "\(before.disk)"] }
        self.size = size
        (customRefused, refused) = ([:], [])
    }

    /// Custom's `part` typed, kept to its digits: what the field then holds.
    @discardableResult
    public mutating func typeCustom(_ part: Part, _ typed: String) -> String {
        let digits = String(typed.filter { $0.isASCII && $0.isNumber })
        custom[part] = digits
        (customRefused[part], refused) = (nil, [])
        return digits
    }

    /// The size chosen, Custom's as typed (an empty field is 0, which the server refuses).
    public var resources: Resources {
        size.preset ?? Resources(cores: Int(custom[.cores] ?? "") ?? 0, memory: Int(custom[.memory] ?? "") ?? 0, disk: Int(custom[.disk] ?? "") ?? 0)
    }

    /// What SIZE says of the size chosen.
    public var sizeHelp: String {
        let size = resources
        return "\(size.cores) core\(size.cores == 1 ? "" : "s") · \(size.memory) GB memory · \(size.disk) GB disk for each workspace."
    }

    /// The rows sent: each given a URL, by its row.
    var sent: [Int] {
        repos.indices.filter { !repos[$0].url.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Each repository given a URL as the server clones it (one typed as a bare host and path taken as https), with its folder.
    var cloned: [(url: String, path: String)] {
        sent.map { (Self.https(repos[$0].url), repos[$0].path) }
    }

    /// The size chosen as the server spells it.
    var spelled: (cpu: Int, memory: String, disk: String) {
        let size = resources
        return (size.cores, "\(size.memory)GB", "\(size.disk)GB")
    }

    /// Every refusal let go, as a send begins.
    mutating func sending() {
        (urlsRefused, pathsRefused, customRefused, refused) = ([:], [:], [:], [])
    }

    /// The server's refusal of `field`, said as `said`, under the field it names: a repository's URL or path, as
    /// `<repositories>[i].url` or `.path` names the i-th repository sent, or one of Custom's fields, as `<computer>.cpu`, `.memory`
    /// or `.disk` names it while Custom is chosen; a part not sent (nil) names none. Whether it names one.
    mutating func refuse(_ field: String, _ said: Refused, repositories: String?, computer: String?) -> Bool {
        if let repositories, field.hasPrefix(repositories + "["), let close = field.firstIndex(of: "]"), let at = Int(field[field.index(field.startIndex, offsetBy: repositories.count + 1) ..< close]),
           sent.indices.contains(at) {
            switch field[close...] {
            case "].path": pathsRefused[sent[at]] = said
            case "].url": urlsRefused[sent[at]] = said
            default: return false
            }
            return true
        }
        let parts = [("cpu", Part.cores), ("memory", .memory), ("disk", .disk)]
        guard let computer, size == .custom, let part = parts.first(where: { field == "\(computer).\($0.0)" })?.1 else { return false }
        customRefused[part] = said
        return true
    }

    /// The folder a repository is cloned to by default: its URL's last part, less `.git`, its query and its fragment; an ssh
    /// address with no folder (`git@host:app`) its part after the colon.
    static func path(of url: String) -> String {
        let address = url.trimmingCharacters(in: .whitespaces).prefix { $0 != "?" && $0 != "#" }
        let last = address.split(separator: "/").last.map { $0.split(separator: ":").last ?? $0 }.map(String.init) ?? ""
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }

    /// `url` as the server clones it: a bare host and path (`github.com/acme/app`) over https; one with a scheme, or an ssh
    /// address, as typed, for the server to say what it takes.
    static func https(_ url: String) -> String {
        let url = url.trimmingCharacters(in: .whitespaces)
        return url.contains("://") || url.contains("@") ? url : "https://" + url
    }
}
