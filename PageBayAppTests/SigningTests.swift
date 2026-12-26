import Foundation
import PageBayCore
import Testing
@testable import PageBay

@MainActor struct SigningTests {
    @Test func withoutACertificateNothingIsSigned() async throws {
        let desk = SigningDesk(keychain: { [] })
        await desk.lookForCertificates()
        #expect(desk.identity == nil && desk.look(page: 2).lines.count == 1)
        desk.waiting = URL(fileURLWithPath: "/nowhere.p12")
        await desk.open(with: "x")
        #expect(desk.refusal != nil && desk.waiting != nil)
        desk.setAside()
        #expect(desk.refusal == nil && desk.waiting == nil)
    }

    @Test func reasonAndPlaceStandOnThePage() {
        let desk = SigningDesk(keychain: { [] })
        (desk.reason, desk.location) = ("Đồng ý", "Hà Nội")
        let lines = desk.look(page: 1).lines
        #expect(lines.count == 3 && lines[1].contains("Đồng ý") && lines[2].contains("Hà Nội"))
    }
}
