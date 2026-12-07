import Foundation
@_spi(RunestoneInternals) import RunestoneSyntax
import TreeSitter

protocol TreeSitterParserDelegate: AnyObject {
    func parser(_ parser: TreeSitterParser, bytesAt byteIndex: ByteCount) -> TreeSitterTextProviderResult?
}

final class TreeSitterParser {
    weak var delegate: TreeSitterParserDelegate?
    let encoding: TSInputEncoding
    var language: OpaquePointer? {
        didSet {
            parser?.setLanguage(language)
        }
    }
    var canParse: Bool {
        language != nil
    }

    private let parser = TreeSitterParserCore()

    init(encoding: TSInputEncoding) {
        self.encoding = encoding
    }

    func parse(_ string: NSString, oldTree: TreeSitterTree? = nil) -> TreeSitterTree? {
        guard string.length > 0 else {
            return nil
        }
        guard let stringEncoding = encoding.stringEncoding else {
            return nil
        }
        var usedLength = 0
        let buffer = string.getAllBytes(withEncoding: stringEncoding, usedLength: &usedLength)
        defer { buffer?.deallocate() }
        return parser?.parse(bytes: buffer, count: usedLength, encoding: encoding, reusing: oldTree?.storage)
            .map(TreeSitterTree.init)
    }

    func parse(oldTree: TreeSitterTree? = nil) -> TreeSitterTree? {
        let input = TreeSitterTextInput(encoding: encoding) { [weak self] byteIndex, _ in
            if let self = self {
                return self.delegate?.parser(self, bytesAt: byteIndex)
            } else {
                return nil
            }
        }
        defer { input.deallocate() }
        return parser?.parse(input: input.makeTSInput(), reusing: oldTree?.storage).map(TreeSitterTree.init)
    }

    @discardableResult
    func setIncludedRanges(_ ranges: [TreeSitterTextRange]) -> Bool {
        parser?.setIncludedRanges(ranges.map(\.rawValue)) ?? false
    }

    func removeAllIncludedRanges() {
        parser?.setIncludedRanges([])
    }
}

extension TSInputEncoding {
    static var preferredUTF16: TSInputEncoding {
        String.preferredUTF16Encoding == .utf16LittleEndian ? TSInputEncodingUTF16LE : TSInputEncodingUTF16BE
    }
}

private extension TSInputEncoding {
    var stringEncoding: String.Encoding? {
        switch self {
        case TSInputEncodingUTF8:
            return .utf8
        case TSInputEncodingUTF16LE:
            return .utf16LittleEndian
        case TSInputEncodingUTF16BE:
            return .utf16BigEndian
        default:
            return nil
        }
    }
}
