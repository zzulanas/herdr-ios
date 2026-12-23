import Testing
@testable import HerdrKit

@Suite struct APNsKeyIDTests {
    @Test func keyIDFollowsTheChosenFile() {
        var id = APNsKeyID()
        id.choseFile(named: "AuthKey_ABCDE12345.p8")
        #expect(id.text == "ABCDE12345")
        id.choseFile(named: "AuthKey_FGHIJ67890.p8")
        #expect(id.text == "FGHIJ67890")
        id.choseFile(named: "renamed.p8")
        #expect(id.text == "")      // the last file's id would be wrong for this key
    }

    @Test func typedKeyIDIsKept() {
        var id = APNsKeyID()
        id.text = "TYPED12345"
        id.choseFile(named: "AuthKey_ABCDE12345.p8")
        #expect(id.text == "TYPED12345")
        id = APNsKeyID()
        id.choseFile(named: "AuthKey_ABCDE12345.p8")
        id.text = "TYPED12345"
        id.choseFile(named: "AuthKey_FGHIJ67890.p8")
        #expect(id.text == "TYPED12345")
        id.text = ""                // cleared by hand: nothing typed to keep
        id.choseFile(named: "AuthKey_FGHIJ67890.p8")
        #expect(id.text == "FGHIJ67890")
    }
}
