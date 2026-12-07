import Foundation
import TreeSitter

struct TreeSitterQueryPredicate {
    enum Step {
        case capture(UInt32)
        case string(String)
    }

    let name: String
    let steps: [Step]
}

@_spi(RunestoneInternals)
public struct TreeSitterQueryPattern {
    public let properties: [String: String]

    private let conditions: [Condition]
    let foldPredicates: [TreeSitterQueryPredicate]

    init(predicates: [TreeSitterQueryPredicate]) {
        var properties: [String: String] = [:]
        var conditions: [Condition] = []
        var foldPredicates: [TreeSitterQueryPredicate] = []
        for predicate in predicates {
            switch predicate.name {
            case "set!":
                if predicate.steps.count == 2,
                   case .string(let key) = predicate.steps[0], case .string(let value) = predicate.steps[1] {
                    properties[key] = value
                }
            case "trim!", "offset!", "has-parent?", "not-has-parent?":
                foldPredicates.append(predicate)
            default:
                conditions.append(Condition(predicate: predicate))
            }
        }
        self.properties = properties
        self.conditions = conditions
        self.foldPredicates = foldPredicates
    }

    public func matches(_ captures: UnsafeBufferPointer<TSQueryCapture>, text: NSString) -> Bool {
        foldPredicates.isEmpty && conditionsMatch(captures, text: text)
    }

    func conditionsMatch(_ captures: UnsafeBufferPointer<TSQueryCapture>, text: NSString) -> Bool {
        conditions.allSatisfy { condition in
            condition.matches { Self.captureText($0, in: captures, text: text) }
        }
    }

    static func captureText(_ id: UInt32, in captures: UnsafeBufferPointer<TSQueryCapture>, text: NSString) -> String? {
        guard let capture = captures.first(where: { $0.index == id }) else {
            return nil
        }
        let start = Int(ts_node_start_byte(capture.node)) / 2
        let end = Int(ts_node_end_byte(capture.node)) / 2
        guard start <= end, end <= text.length else {
            return nil
        }
        return text.substring(with: NSRange(location: start, length: end - start))
    }
}

private extension TreeSitterQueryPattern {
    enum Condition {
        case equalsString(UInt32, String, isPositive: Bool)
        case equalsCapture(UInt32, UInt32, isPositive: Bool)
        case matchesPattern(UInt32, String, isPositive: Bool)
        case unsupported

        init(predicate: TreeSitterQueryPredicate) {
            guard predicate.steps.count == 2, case .capture(let lhs) = predicate.steps[0] else {
                self = .unsupported
                return
            }
            switch (predicate.name, predicate.steps[1]) {
            case ("eq?", .string(let rhs)), ("not-eq?", .string(let rhs)):
                self = .equalsString(lhs, rhs, isPositive: predicate.name == "eq?")
            case ("eq?", .capture(let rhs)), ("not-eq?", .capture(let rhs)):
                self = .equalsCapture(lhs, rhs, isPositive: predicate.name == "eq?")
            case ("match?", .string(let pattern)), ("not-match?", .string(let pattern)):
                self = .matchesPattern(lhs, pattern, isPositive: predicate.name == "match?")
            default:
                self = .unsupported
            }
        }

        func matches(captureText: (UInt32) -> String?) -> Bool {
            switch self {
            case let .equalsString(lhs, rhs, isPositive):
                guard let text = captureText(lhs) else {
                    return false
                }
                return (text == rhs) == isPositive
            case let .equalsCapture(lhs, rhs, isPositive):
                guard let lhsText = captureText(lhs), let rhsText = captureText(rhs) else {
                    return false
                }
                return (lhsText == rhsText) == isPositive
            case let .matchesPattern(id, pattern, isPositive):
                guard let text = captureText(id) else {
                    return false
                }
                return (text.range(of: pattern, options: .regularExpression) != nil) == isPositive
            case .unsupported:
                return false
            }
        }
    }
}
