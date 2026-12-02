import Foundation
import Testing
import AnisetteKit
@testable import SideSign

// Run with scripts/test-anisette-wire.py. All identifiers and blobs are public
// fixtures; the real production provider talks only to the loopback server.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SIDESIGN_WIRE_FIXTURE"] != nil))
struct RemoteAnisetteWireTests {
    private let identifier = Array(UInt8(0)...UInt8(15))
    private let blob = Array("fixture-adi-pb".utf8)
    private var endpoint: URL { URL(string: ProcessInfo.processInfo.environment["SIDESIGN_WIRE_FIXTURE"]!)! }
    private func stats() async throws -> [String: Int] {
        var request = URLRequest(url: endpoint.appendingPathComponent("_fixture/stats"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONDecoder().decode([String: Int].self, from: data)
    }

    @Test func getHeadersRetainsTheProvisionedIdentity() async throws {
        let provider = RemoteAnisetteDataProvider(serverURL: endpoint)
        let response = try await provider.getAnisetteHeaders(libDir: "", provisioningDir: "", identifier: identifier, adiPb: blob)
        #expect(response.oneTimePassword == Data("fixture-otp".utf8).base64EncodedString())
        #expect(response.machineID == Data("fixture-machine".utf8).base64EncodedString())
    }

    @Test func importedBase64IdentitySurvivesManagerAndProviderWithoutReprovisioning() async throws {
        let raw = Data(base64Encoded: "AAECAwQFBgcICQoLDA0ODw==")!
        let uuid = raw.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = AnisetteDataManager(mode: .remote(server: endpoint), baseDirectory: folder)
        let before = try await stats()
        let result = try await manager.fetchAnisetteData(identifier: uuid, existingAdiBlob: Data(blob))
        let headers = AnisetteDataManager.toHTTPHeaders(data: result.data)
        #expect(headers["X-Mme-Device-Id"]?.lowercased() == "00010203-0405-0607-0809-0a0b0c0d0e0f")
        #expect(headers["X-Apple-I-MD-LU"]?.lowercased() == "be45cb2605bf36bebde684841a28f0fd43c69850a3dce5fedba69928ee3a8991")
        #expect(result.newAdiBlob == nil)
        let after = try await stats()
        #expect(after["headers"] == before["headers"].map { $0 + 1 })
        #expect(after["provisions"] == before["provisions"])
    }

    @Test func webSocketProvisioningUsesTheSameRawIdentifier() async throws {
        let provider = RemoteAnisetteDataProvider(serverURL: endpoint)
        let started = try await provider.startProvision(libDir: "", provisioningDir: "", identifier: identifier, spim: Array("fixture-spim".utf8))
        #expect(started.cpim == Data("fixture-cpim".utf8))
        let result = try await provider.endProvision(libDir: "", provisioningDir: "", identifier: identifier,
            session: started.session, ptm: Array("fixture-ptm".utf8), tk: Array("fixture-tk".utf8))
        #expect(result == Data(blob))
    }

    @Test func remoteIdentityDefaultsPreserveExplicitHeaderOverrides() async throws {
        let raw = Data(identifier)
        let uuid = raw.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = AnisetteDataManager(mode: .remote(server: endpoint), baseDirectory: folder)
        var custom = AnisetteRequestHeaders()
        custom.localUserID = String(repeating: "a", count: 64)
        custom.deviceID = "01234567-89AB-CDEF-0123-456789ABCDEF"
        let result = try await manager.fetchAnisetteData(identifier: uuid, existingAdiBlob: Data(blob), headers: custom)
        let headers = AnisetteDataManager.toHTTPHeaders(data: result.data)
        #expect(headers["X-Apple-I-MD-LU"] == custom.localUserID)
        #expect(headers["X-Mme-Device-Id"] == custom.deviceID)
        #expect(result.newAdiBlob == nil)
    }

    @Test func invalidIdentifierSizesAreRejectedBeforeAnyNetworkRequest() async throws {
        let provider = RemoteAnisetteDataProvider(serverURL: endpoint)
        let before = try await stats()
        for count in [0, 15, 17, 32] {
            do {
                _ = try await provider.getAnisetteHeaders(libDir: "", provisioningDir: "", identifier: Array(repeating: 1, count: count), adiPb: blob)
                Issue.record("Invalid identifier was accepted")
            } catch { #expect(error as? SideSign.AnisetteError != nil) }
            do {
                _ = try await provider.startProvision(libDir: "", provisioningDir: "", identifier: Array(repeating: 1, count: count), spim: [1])
                Issue.record("Invalid provisioning identifier was accepted")
            } catch { #expect(error as? SideSign.AnisetteError != nil) }
        }
        let after = try await stats()
        #expect(after["requests"] == before["requests"])
    }

    @Test func v3IdentityRefusalDoesNotFallBackToSharedV1() async throws {
        let provider = RemoteAnisetteDataProvider(serverURL: endpoint)
        let before = try await stats()
        do {
            _ = try await provider.getAnisetteHeaders(libDir: "", provisioningDir: "", identifier: identifier, adiPb: [0])
            Issue.record("A refused ADI blob was accepted")
        } catch { #expect(error as? SideSign.AnisetteError != nil) }
        let after = try await stats()
        #expect(after["legacy"] == before["legacy"])
    }
}
