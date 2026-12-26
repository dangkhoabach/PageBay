import Foundation
import Testing
@testable import PageBayCore

struct SearchTests {
    private func found(_ words: String, in text: String, wholeWords: Bool = false) -> [String] {
        let search = SearchText(text)
        return search.ranges(of: words, wholeWords: wholeWords).map { (search.text as NSString).substring(with: $0) }
    }

    @Test func wordsAreFoundWithAndWithoutAccents() {
        let text = "Nghị định về hoà giải. NGHỊ\nĐỊNH này thay nghỉ định cũ."
        #expect(found("nghi dinh", in: text) == ["Nghị định", "NGHỊ\nĐỊNH", "nghỉ định"])
        #expect(found("nghị định", in: text) == ["Nghị định", "NGHỊ\nĐỊNH"])
        #expect(found("hòa giải", in: text) == ["hoà giải"])
        #expect(found("NGHỊ   định", in: text.decomposedStringWithCanonicalMapping).count == 2)
        #expect(found("dinh", in: "Đinh đình ở").count == 2)
        #expect(found("ngh", in: "ngh ngh nghngh") == ["ngh", "ngh", "ngh", "ngh"])
        #expect(found(" ", in: text).isEmpty && found("", in: text).isEmpty && found("a", in: "").isEmpty)
    }

    @Test func wholeWordsAndTheirSurroundings() {
        #expect(found("an", in: "an toàn, ban an", wholeWords: true).count == 2)
        #expect(found("50%", in: "giảm 50% và 150%", wholeWords: true) == ["50%"])
        let search = SearchText("Căn cứ Luật Tổ chức Chính phủ ngày 18 tháng 02 năm 2025 của Quốc hội khoá mười lăm"), around = search.surroundings(of: search.ranges(of: "18 thang 02")[0], reach: 20)
        #expect(around == ("Chính phủ ngày ", "18 tháng 02", " năm 2025 của Quốc"))
        #expect(found("quyết định", in: "QUYẾT ĐNNH") == ["QUYẾT ĐỊNH"])
        #expect(found("x²", in: "ﬁle x² ligature").count == 1 && found("file", in: "ﬁle").count == 1)
    }

    @Test func aLongTextTakesNoTime() {
        let text = String(repeating: Samples.sentences.joined(separator: "\n"), count: 2000), start = ContinuousClock.now
        #expect(SearchText(text).ranges(of: "hop dong").isEmpty)
        #expect(ContinuousClock.now - start < .seconds(5))
    }
}
