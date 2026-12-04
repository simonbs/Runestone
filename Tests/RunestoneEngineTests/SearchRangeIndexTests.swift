import RunestoneEngine
import XCTest

final class SearchRangeIndexTests: XCTestCase {
    func testUnsortedOverlappingResultsKeepOriginalOrderAndAppearOnlyOnce() {
        let ranges = [NSRange(location: 30, length: 10), NSRange(location: 0, length: 100),
                      NSRange(location: 5, length: 2), NSRange(location: 30, length: 10)]
        let index = SearchRangeIndex(ranges: ranges)
        XCTAssertEqual(index.indices(intersecting: [NSRange(location: 35, length: 2), NSRange(location: 38, length: 20)]), [0, 1, 3])
        XCTAssertEqual(index.indices(intersecting: [NSRange(location: 6, length: 1)]), [1, 2])
        XCTAssertEqual(index.indices(intersecting: [NSRange(location: 40, length: 60)]), [1])
        XCTAssertTrue(index.indices(intersecting: [NSRange(location: 100, length: 1)]).isEmpty)
    }

    func testInvalidEmptyAndOverflowingRangesAreIgnored() {
        let invalid = [NSRange(location: NSNotFound, length: 1), NSRange(location: -1, length: 1),
                       NSRange(location: 0, length: 0), NSRange(location: Int.max - 1, length: 3),
                       NSRange(location: 1, length: -1)]
        let index = SearchRangeIndex(ranges: invalid + [NSRange(location: 10, length: 5)])
        XCTAssertEqual(index.indices(intersecting: invalid + [NSRange(location: 0, length: 20)]), [5])
        XCTAssertTrue(SearchRangeIndex(ranges: []).indices(intersecting: [NSRange(location: 0, length: 10)]).isEmpty)
    }

    func testDisjointViewportsSkipResultsBetweenThemIncludingFoldedText() {
        let ranges = (0 ..< 100_000).map { NSRange(location: $0 * 10, length: 5) }
        let index = SearchRangeIndex(ranges: ranges)
        let visible = [NSRange(location: 30, length: 15), NSRange(location: 999_980, length: 20)]
        XCTAssertEqual(index.indices(intersecting: visible), [3, 4, 99_998, 99_999])
    }

    func testIndexedQueriesMatchLinearIntersectionForNestedRangesAndManyViewports() {
        let ranges = (0 ..< 200).reversed().map { NSRange(location: $0 * 7, length: 1 + ($0 * 13) % 400) }
        let index = SearchRangeIndex(ranges: ranges)
        for start in stride(from: 0, through: 1_800, by: 11) {
            let visible = [NSRange(location: start, length: 19), NSRange(location: start + 75, length: 35)]
            let expected = ranges.indices.filter { result in
                visible.contains { NSIntersectionRange(ranges[result], $0).length > 0 }
            }
            XCTAssertEqual(index.indices(intersecting: visible), expected)
        }
    }
}
