import Foundation
import Testing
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

    @Test func webSocketProvisioningUsesTheSameRawIdentifier() async throws {
        let provider = RemoteAnisetteDataProvider(serverURL: endpoint)
        let started = try await provider.startProvision(libDir: "", provisioningDir: "", identifier: identifier, spim: Array("fixture-spim".utf8))
        #expect(started.cpim == Data("fixture-cpim".utf8))
        let result = try await provider.endProvision(libDir: "", provisioningDir: "", identifier: identifier,
            session: started.session, ptm: Array("fixture-ptm".utf8), tk: Array("fixture-tk".utf8))
        #expect(result == Data(blob))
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
