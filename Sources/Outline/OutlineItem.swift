import AppKit
import SwiftUI

struct OutlineItem: Identifiable {
    var id: Int
    var title: String
    var range: NSRange
    var indent: Indent
    var kind: Kind?

    var style: Style { kind?.style ?? [] }
    var isSeparator: Bool { kind == .separator }

    init(title: String, range: NSRange, kind: Kind? = nil, indent: Indent = .level(0)) {
        var hasher = Hasher()
        hasher.combine(title)
        hasher.combine(range.location)
        hasher.combine(range.length)
        self.id = hasher.finalize()
        self.title = title
        self.range = range
        self.indent = indent
        self.kind = kind
    }

    static func separator(range: NSRange, indent: Indent = .level(0)) -> Self {
        var hasher = Hasher()
        hasher.combine("__separator__")
        hasher.combine(range.location)
        let id = hasher.finalize()
        return Self(id: id, title: "", range: range, kind: .separator, indent: indent)
    }

    private init(id: Int, title: String, range: NSRange, kind: Kind? = nil, indent: Indent = .level(0)) {
        self.id = id
        self.title = title
        self.range = range
        self.indent = indent
        self.kind = kind
    }

    enum Kind: CaseIterable, Equatable {
        case container
        case value
        case function
        case title
        case heading(Int?)
        case mark
        case separator

        static let levelRange = 1...7

        static let allCases: [Self] = [
            .container, .value, .function, .title, .heading(nil), .mark, .separator,
        ]
    }

    struct Style: OptionSet {
        var rawValue: Int

        static let bold = Self(rawValue: 1 << 0)
        static let italic = Self(rawValue: 1 << 1)

        init(rawValue: Int) { self.rawValue = rawValue }
    }

    enum Indent: Equatable {
        case string(String)
        case level(Int)

        var level: Int? {
            switch self {
            case .string: nil
            case .level(let level): level
            }
        }
    }
}

extension OutlineItem: Equatable {
    static func == (lhs: OutlineItem, rhs: OutlineItem) -> Bool {
        lhs.id == rhs.id && lhs.range == rhs.range
    }
}

extension OutlineItem: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension OutlineItem.Kind {
    var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }

    var style: OutlineItem.Style {
        switch self {
        case .container: [.bold]
        case .value: []
        case .function: []
        case .title: []
        case .heading: []
        case .mark: [.bold]
        case .separator: []
        }
    }

    var color: NSColor {
        switch self {
        case .container: .systemBlue
        case .value: .systemGreen
        case .function: .systemOrange
        case .title: .systemTeal
        case .heading: .systemIndigo
        case .mark: .systemRed
        case .separator: .systemGray
        }
    }

    var symbolName: String {
        switch self {
        case .container: "cube.square.fill"
        case .value: "dot.square.fill"
        case .function: "f.cursive.square.fill"
        case .title: "tag.square.fill"
        case .heading(nil): "list.bullet.rectangle.fill"
        case .heading(let level?): "\(level).square.fill"
        case .mark: "flag.fill"
        case .separator: "minus"
        }
    }

    var label: String {
        switch self {
        case .container: "容器"
        case .value: "值"
        case .function: "函数"
        case .title: "标题"
        case .heading(let level?): "标题 \(level)"
        case .heading(nil): "标题"
        case .mark: "标记"
        case .separator: "分隔线"
        }
    }
}

extension BidirectionalCollection<OutlineItem> {
    func item(at location: Int) -> Element? {
        self.last { $0.range.location <= location && !$0.isSeparator }
    }

    func previousItem(for range: NSRange) -> OutlineItem? {
        guard let currentIndex = self.indexOfItem(at: range.lowerBound) else { return nil }
        return self[..<currentIndex].last { !$0.isSeparator }
    }

    func nextItem(for range: NSRange) -> OutlineItem? {
        if let first = self.first(where: { !$0.isSeparator }), range.upperBound < first.range.location {
            return first
        }
        guard let currentIndex = self.indexOfItem(at: range.upperBound),
              currentIndex <= self.endIndex
        else { return nil }
        return self[self.index(after: currentIndex)...].first { !$0.isSeparator }
    }

    private func indexOfItem(at location: Int) -> Index? {
        self.lastIndex { $0.range.location <= location && !$0.isSeparator }
    }
}

extension BidirectionalCollection where Element: Identifiable {
    var removingDuplicateIDs: [Element] {
        var seenIDs: Set<Element.ID> = []
        var uniqueItems: [Element] = []
        uniqueItems.reserveCapacity(self.count)
        for element in self {
            guard seenIDs.insert(element.id).inserted else { continue }
            uniqueItems.append(element)
        }
        return uniqueItems
    }
}