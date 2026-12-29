import SwiftUI

/// One block of a markdown message. SwiftUI's `Text` styles only what is inline, so headings,
/// lists, code and tables have to be laid out from these. Parsing is pure.
struct MarkdownBlock: Equatable {
    enum Kind: Equatable {
        case paragraph
        case heading(level: Int)
        case listItem(marker: String, depth: Int)
        case code
        case quote
        case rule
        /// Rows of cells; the first is the header.
        case table(rows: [[AttributedString]])
    }

    var kind: Kind
    var text = AttributedString()

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        guard let parsed = try? AttributedString(markdown: markdown, options: .init(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )) else { return [MarkdownBlock(kind: .paragraph, text: AttributedString(markdown))] }

        var blocks: [MarkdownBlock] = []
        var open: Int?
        var table: [Int: [Int: AttributedString]] = [:]
        for run in parsed.runs {
            guard let components = run.presentationIntent?.components, let inner = components.first else { continue }
            var text = AttributedString(parsed[run.range])
            text.presentationIntent = nil

            if let outer = components.last, case .table = outer.kind {
                if open != outer.identity {
                    open = outer.identity
                    table = [:]
                    blocks.append(MarkdownBlock(kind: .table(rows: [])))
                }
                var row = 0, column = 0
                for component in components {
                    if case .tableCell(let index) = component.kind { column = index }
                    if case .tableRow(let index) = component.kind { row = index }
                }
                table[row, default: [:]][column, default: AttributedString()].append(text)
                blocks[blocks.count - 1].kind = .table(rows: table.keys.sorted().map { row in
                    table[row]!.keys.sorted().map { table[row]![$0]! }
                })
            } else if open == inner.identity {
                blocks[blocks.count - 1].text.append(text)
            } else {
                open = inner.identity
                let kind = kind(of: components)
                if kind == .code, text.characters.last == "\n" { text.characters.removeLast() }
                blocks.append(MarkdownBlock(kind: kind, text: kind == .rule ? AttributedString() : text))
            }
        }
        return blocks
    }

    private static func kind(of components: [PresentationIntent.IntentType]) -> Kind {
        var ordinal: Int?
        var ordered: Bool?
        var depth = 0
        var quoted = false
        for component in components {
            switch component.kind {
            case .header(let level): return .heading(level: level)
            case .codeBlock: return .code
            case .thematicBreak: return .rule
            case .listItem(let number): ordinal = ordinal ?? number
            case .orderedList:
                ordered = ordered ?? true
                depth += 1
            case .unorderedList:
                ordered = ordered ?? false
                depth += 1
            case .blockQuote: quoted = true
            default: break
            }
        }
        if let ordinal { return .listItem(marker: ordered == true ? "\(ordinal)." : "•", depth: max(0, depth - 1)) }
        return quoted ? .quote : .paragraph
    }
}

/// A markdown message laid out block by block.
struct MarkdownText: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            ForEach(Array(MarkdownBlock.parse(markdown).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: MarkdownBlock) -> some View {
        switch block.kind {
        case .paragraph:
            Text(block.text).fixedSize(horizontal: false, vertical: true)
        case .heading(let level):
            Text(block.text)
                .font(.system(size: level == 1 ? 20 : level == 2 ? 17 : 14, weight: .semibold))
                .padding(.top, 2)
        case .listItem(let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(AuraTheme.textSecondary).frame(minWidth: 14, alignment: .trailing)
                Text(block.text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * AuraTheme.Space.lg)
        case .code:
            ScrollView(.horizontal) {
                Text(block.text).font(.system(size: 12, design: .monospaced)).padding(AuraTheme.Space.sm)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
        case .quote:
            Text(block.text)
                .foregroundStyle(AuraTheme.textSecondary)
                .padding(.leading, AuraTheme.Space.md)
                .overlay(alignment: .leading) { AuraTheme.border.frame(width: 2) }
                .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Divider()
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: AuraTheme.Space.md, verticalSpacing: 5) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell).fontWeight(index == 0 ? .semibold : .regular)
                        }
                    }
                    if index == 0 { Divider() }
                }
            }
        }
    }
}
