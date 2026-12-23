import Foundation
import KikitoriR2

/// Abstract remote storage so sync logic can be tested without network access.
public protocol R2RemoteStorage: Sendable {
    func verifyConnection(config: R2ConnectionConfig) async throws
    /// Returns the ETag. Throws `R2Error.changedMeanwhile` when `condition` does not hold.
    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String
    func getObject(config: R2ConnectionConfig, key: String, unlessETag: String?, largest: Int) async throws -> R2Reading
    func deleteObject(config: R2ConnectionConfig, key: String) async throws
    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary]
}

public struct LiveR2RemoteStorage: R2RemoteStorage {
    let client: CloudflareR2Client

    public init(client: CloudflareR2Client = CloudflareR2Client()) {
        self.client = client
    }

    public func verifyConnection(config: R2ConnectionConfig) async throws {
        try await client.verifyConnection(config: config)
    }

    public func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String {
        try await client.putObject(config: config, key: key, data: data, contentType: contentType, condition: condition)
    }

    public func getObject(config: R2ConnectionConfig, key: String, unlessETag etag: String?, largest: Int) async throws -> R2Reading {
        try await client.getObject(config: config, key: key, unlessETag: etag, largest: largest)
    }

    public func deleteObject(config: R2ConnectionConfig, key: String) async throws {
        try await client.deleteObject(config: config, key: key)
    }

    public func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary] {
        try await client.listAllObjects(config: config, prefix: prefix)
    }
}
