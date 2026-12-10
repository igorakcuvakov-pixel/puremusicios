import Testing
import Core
@testable import Presentation

struct ArtistCreditTargetTests {
    @Test func creditOpensChannelOrSearchesByName() {
        #expect(ArtistModel.Target(ArtistCredit(name: "slō", browseID: "UCicBs5c3f4rp7dcc-Oo7Fmg"))
                == .browseID("UCicBs5c3f4rp7dcc-Oo7Fmg", name: "slō"))
        #expect(ArtistModel.Target(ArtistCredit(name: "Odd Era.")) == .name("Odd Era."))
    }
}
