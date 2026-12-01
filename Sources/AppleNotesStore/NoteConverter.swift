import Foundation

/// Converts a note's protobuf content (text plus attribute runs) to Markdown, keeping headings, lists,
/// checklists, code blocks, links, inline styles and attachments. Ported from ReadwiseExportAppleNotes'
/// ConvertNote, itself after Obsidian Importer's Apple Notes converter.
final class NoteConverter {
    enum StyleType: Int32 {
        case title = 0, heading = 1, subheading = 2, monospaced = 4
        case dottedList = 100, dashedList = 101, numberedList = 102, checkbox = 103

        var isList: Bool { [.dottedList, .dashedList, .numberedList, .checkbox].contains(self) }
    }
    enum FontWeight: Int32 { case regular = 0, bold = 1, italic = 2, boldItalic = 3 }
    enum Baseline: Int32 { case sub = -1, normal = 0, superscript = 1 }
    enum Alignment: Int32 { case left = 0, centre = 1, right = 2, justify = 3 }
    /// A formatting span that continues across fragments.
    enum MultiRun { case none, list, monospaced, alignment }

    struct Fragment {
        var attributes: AttributeRun
        var text: String
    }

    let note: Note
    let context: ConversionContext
    /// Converting a table cell: line breaks become `<br>` and pipes are escaped.
    let inTable: Bool
    private var listNumber = 0
    private var listIndent = 0
    private var multiRun = MultiRun.none

    init(note: Note, context: ConversionContext = ConversionContext(), inTable: Bool = false) {
        self.note = note
        self.context = context
        self.inTable = inTable
    }

    func markdown() -> String {
        let fragments = parseFragments()
        var converted = ""
        for (index, fragment) in fragments.enumerated() {
            var attributes = fragment.attributes
            let atLineStart = index == 0 || fragments[index - 1].text.contains("\n")
            converted += openOrCloseMultiRun(for: attributes)
            let blank = fragment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if blank || multiRun == .monospaced {
                converted += fragment.text
            } else if attributes.hasAttachmentInfo {
                converted += attachment(attributes.attachmentInfo)
            } else if attributes.hasSuperscript || attributes.hasUnderlined || attributes.hasColor
                || attributes.hasFont || multiRun == .alignment {
                converted += htmlStyled(&attributes, fragment.text, atLineStart: atLineStart)
            } else {
                converted += markdownStyled(&attributes, fragment.text, atLineStart: atLineStart)
            }
        }
        // Close any open code block or alignment.
        if multiRun != .none { converted += openOrCloseMultiRun(for: AttributeRun()) }
        let markdown = converted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard inTable else { return markdown }
        return markdown.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>")
    }

    /// Splits the note text by attribute runs, merging neighbouring runs with identical attributes.
    private func parseFragments() -> [Fragment] {
        let runs = note.attributeRun
        let text = note.noteText as NSString
        var fragments: [Fragment] = []
        var runIndex = 0
        var offset = 0
        while runIndex < runs.count {
            var attributes = runs[runIndex]
            var fragmentText = ""
            var nextIsSame = true
            repeat {
                attributes = runs[runIndex]
                let length = Int(attributes.length)
                if offset + length <= text.length {
                    fragmentText += text.substring(with: NSRange(location: offset, length: length))
                }
                offset += length
                nextIsSame = runIndex < runs.count - 1 && Self.sameAttributes(attributes, runs[runIndex + 1])
                runIndex += 1
            } while nextIsSame
            // Split off line breaks and surrounding whitespace, as Obsidian Importer does, so styles
            // never wrap a line break and blank pieces pass through unchanged.
            for piece in Self.split(fragmentText) {
                fragments.append(Fragment(attributes: attributes, text: piece))
            }
        }
        return fragments
    }

    /// Pieces of `text` split around leading/trailing whitespace and line breaks (with their surrounding
    /// spaces), keeping the separators as their own pieces.
    static func split(_ text: String) -> [String] {
        var pieces: [String] = []
        var rest = Substring(text)
        while let match = rest.firstMatch(of: #/^\s+|\s*\n\s*|\s+$/#) {
            if match.range.lowerBound > rest.startIndex { pieces.append(String(rest[..<match.range.lowerBound])) }
            if !match.range.isEmpty { pieces.append(String(rest[match.range])) }
            rest = rest[match.range.upperBound...]
            if match.range.isEmpty { break }
        }
        if !rest.isEmpty { pieces.append(String(rest)) }
        return pieces
    }

    // MARK: Code blocks, lists and alignment

    private func openOrCloseMultiRun(for attributes: AttributeRun) -> String {
        let style = attributes.hasParagraphStyle ? StyleType(rawValue: attributes.paragraphStyle.styleType) : nil
        var prefix = closeMultiRunIfEnded(attributes, style: style)
        // A span can end and another start on the same fragment.
        guard multiRun == .none else { return prefix }
        if style == .monospaced {
            multiRun = .monospaced
            prefix += "\n```\n"
        } else if style?.isList == true {
            multiRun = .list
            if attributes.paragraphStyle.indentAmount > 0 { prefix += "\n- &nbsp;\n" }
        } else if attributes.hasParagraphStyle, attributes.paragraphStyle.hasAlignment,
            let alignment = Alignment(rawValue: attributes.paragraphStyle.alignment), alignment != .left {
            // Only centred, right or justified text opens an alignment span; left is the default.
            multiRun = .alignment
        }
        return prefix
    }

    private func closeMultiRunIfEnded(_ attributes: AttributeRun, style: StyleType?) -> String {
        let paragraphStyle = attributes.paragraphStyle
        switch multiRun {
        case .list:
            let leftList = paragraphStyle.indentAmount == 0 && style?.isList != true
            if attributes.hasParagraphStyle && (leftList || isBlockAttachment(attributes)) { multiRun = .none }
        case .monospaced:
            if style != .monospaced {
                multiRun = .none
                return "```\n"
            }
        case .alignment:
            if !attributes.hasParagraphStyle || !paragraphStyle.hasAlignment
                || paragraphStyle.alignment == Alignment.left.rawValue {
                multiRun = .none
            }
        case .none:
            break
        }
        return ""
    }

    // MARK: Inline styles

    /// Styles Markdown can't express (underline, colour, font size…) as HTML. Notes turns written headings
    /// into 24pt/18pt bold spans, so those convert back to `#` and `##`.
    private func htmlStyled(_ attributes: inout AttributeRun, _ fragment: String, atLineStart: Bool) -> String {
        let plain = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = Self.htmlTags(attributes, plain)
        var style = Self.cssStyle(attributes)
        if let href = href(for: attributes.link) {
            let styleAttribute = style.isEmpty ? "" : " style=\"\(style)\""
            text = "<a href=\"\(href)\"\(styleAttribute)>\(text)</a>"
            style = ""
        }
        if !style.isEmpty {
            text = "<span style=\"\(style)\">\(text)</span>"
            if text == "<span style=\"font-size:24pt;\"><b>\(plain)</b></span>" {
                text = "# \(plain)"
            } else if text == "<span style=\"font-size:18pt;\"><b>\(plain)</b></span>" {
                text = "## \(plain)"
            }
        }
        return atLineStart ? paragraph(attributes, text) : text
    }

    private static func htmlTags(_ attributes: AttributeRun, _ plain: String) -> String {
        var text = plain
        if attributes.strikethrough != 0 { text = "<s>\(text)</s>" }
        if attributes.emphasisStyle != 0 { text = "<mark>\(text)</mark>" }
        if attributes.underlined != 0 { text = "<u>\(text)</u>" }
        if attributes.superscript == Baseline.superscript.rawValue {
            text = "<sup>\(text)</sup>"
        } else if attributes.superscript == Baseline.sub.rawValue {
            text = "<sub>\(text)</sub>"
        }
        switch FontWeight(rawValue: attributes.fontWeight) {
        case .bold: return "<b>\(text)</b>"
        case .italic: return "<i>\(text)</i>"
        case .boldItalic: return "<b><i>\(text)</i></b>"
        default: return text
        }
    }

    private static func cssStyle(_ attributes: AttributeRun) -> String {
        var style = ""
        if attributes.hasFont {
            let size = attributes.font.pointSize
            if size == 24 || size == 18 { style += "font-size:\(Int(size))pt;" }
            let name = attributes.font.fontName
            if !name.isEmpty && !name.contains("AppleColorEmojiUI") { style += "font-family:\(name);" }
        }
        if attributes.hasColor { style += "color:\(hex(attributes.color));" }
        return style
    }

    private func markdownStyled(_ attributes: inout AttributeRun, _ fragment: String, atLineStart: Bool) -> String {
        var text = fragment
        switch FontWeight(rawValue: attributes.fontWeight) {
        case .bold: text = "**\(text)**"
        case .italic: text = "*\(text)*"
        case .boldItalic: text = "***\(text)***"
        default: break
        }
        if attributes.strikethrough != 0 { text = "~~\(text)~~" }
        // Highlighted text (any of Notes' five colors). `<mark>` rather than `==`, which plain Markdown
        // renderers (such as Ink) leave as literal text.
        if attributes.emphasisStyle != 0 { text = "<mark>\(text)</mark>" }
        if attributes.link != text, let href = href(for: attributes.link) { text = "[\(text)](\(href))" }
        return atLineStart ? paragraph(attributes, text) : text
    }

    // MARK: Paragraphs

    private func paragraph(_ attributes: AttributeRun, _ text: String) -> String {
        let paragraphStyle = attributes.paragraphStyle
        let style = paragraphStyle.hasStyleType ? StyleType(rawValue: paragraphStyle.styleType) : nil
        let indentAmount = Int(paragraphStyle.hasIndentAmount ? paragraphStyle.indentAmount : 0)
        let indent = String(repeating: "\t", count: indentAmount)
        var prelude = paragraphStyle.blockQuote == 1 ? "> " : ""
        // A numbered list restarts when its style or indentation changes.
        if listNumber != 0 && (style != .numberedList || listIndent != indentAmount) {
            listIndent = indentAmount
            listNumber = 0
        }
        switch style {
        case .title: return "\(prelude)# \(text)"
        case .heading: return "\(prelude)## \(text)"
        case .subheading: return "\(prelude)### \(text)"
        case .dashedList, .dottedList: return "\(prelude)\(indent)- \(text)"
        case .numberedList:
            listNumber += 1
            return "\(prelude)\(indent)\(listNumber). \(text)"
        case .checkbox:
            let done = paragraphStyle.hasChecklist && paragraphStyle.checklist.done != 0
            return "\(prelude)\(indent)- [\(done ? "x" : " ")] \(text)"
        default:
            if multiRun == .list { prelude += indent }
            return prelude + text
        }
    }

    // MARK: Attachments and helpers

    /// Where a link points: web links as they are, links to other notes through the context (nil drops
    /// the link and keeps its text).
    func href(for link: String) -> String? {
        if link.isEmpty { return nil }
        return link.hasPrefix(Self.noteLinkPrefix) ? context.noteLink(link) : link
    }

    static let noteLinkPrefix = "applenotes:note/"

    private func isBlockAttachment(_ attributes: AttributeRun) -> Bool {
        attributes.hasAttachmentInfo
            && !attributes.attachmentInfo.typeUti.contains("com.apple.notes.inlinetextattachment")
    }

    private static func hex(_ color: Color) -> String {
        func channel(_ value: Float) -> String {
            String(format: "%02x", Int(max(0, min(255, (value * 255).rounded()))))
        }
        return "#\(channel(color.red))\(channel(color.green))\(channel(color.blue))"
    }

    /// Runs merge when everything but their length matches.
    static func sameAttributes(_ first: AttributeRun, _ second: AttributeRun) -> Bool {
        var first = first
        var second = second
        first.length = 0
        second.length = 0
        return first == second
    }
}
