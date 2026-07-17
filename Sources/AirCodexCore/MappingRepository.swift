import Foundation

public actor MappingRepository {
  public enum RepositoryError: Error {
    case unsupportedSchema(Int)
  }

  private let directoryURL: URL
  private let fileManager: FileManager
  private let encoder: JSONEncoder
  private let decoder: JSONDecoder

  public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
    self.fileManager = fileManager
    if let directoryURL {
      self.directoryURL = directoryURL
    } else {
      let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      self.directoryURL =
        applicationSupport
        .appendingPathComponent("AirCodex", isDirectory: true)
        .appendingPathComponent("Profiles", isDirectory: true)
    }
    encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
  }

  public func loadActiveProfile() throws -> MappingProfile {
    let url = profileURL
    guard fileManager.fileExists(atPath: url.path) else {
      return .defaultProfile
    }
    let data = try Data(contentsOf: url)
    let profile = try decoder.decode(MappingProfile.self, from: data)
    guard profile.schemaVersion == MappingProfile.currentSchemaVersion else {
      throw RepositoryError.unsupportedSchema(profile.schemaVersion)
    }
    return profile
  }

  public func save(_ profile: MappingProfile) throws {
    try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    let data = try encoder.encode(profile)
    try data.write(to: profileURL, options: .atomic)
  }

  public func exportData(_ profile: MappingProfile) throws -> Data {
    try encoder.encode(profile)
  }

  public var profileURL: URL {
    directoryURL.appendingPathComponent("air75-v3-ble.json", isDirectory: false)
  }
}
