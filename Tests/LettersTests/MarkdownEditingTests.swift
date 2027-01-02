import Foundation
import Testing
@testable import LettersCore

/// "|" marks the caret or both ends of the selection, before and after.
private func run(_ marked: String, _ command: (String, NSRange) -> MarkdownEditing.Edit?) -> String? {
    let parts = marked.components(separatedBy: "|")
    let start = parts[0].utf16.count
    let text = parts.joined() as NSString
    guard let edit = command(text as String, NSRange(location: start, length: parts.count == 3 ? parts[1].utf16.count : 0)) else { return nil }
    let result = NSMutableString(string: text.replacingCharacters(in: edit.range, with: edit.replacement))
    if edit.selection.length > 0 { result.insert("|", at: NSMaxRange(edit.selection)) }
    result.insert("|", at: edit.selection.location)
    return result as String
}

private func bold(_ text: String) -> String? { run(text) { MarkdownEditing.toggling(.bold, in: $0, selection: $1) } }
private func italic(_ text: String) -> String? { run(text) { MarkdownEditing.toggling(.italic, in: $0, selection: $1) } }
private func link(_ text: String) -> String? { run(text) { MarkdownEditing.togglingLink(in: $0, selection: $1) } }
private func newline(_ text: String) -> String? { run(text) { MarkdownEditing.insertingNewline("\n", in: $0, selection: $1) } }

/// Adding a style and then removing it gives the same text and selection.
@Test(arguments: [
    ("a wo|rd b", "a **wo|rd** b"),
    ("a word|", "a **word|**"),
    ("a |two words| b", "a **|two words|** b"),
    ("👩‍👩‍👧 |é👍🏽| b", "👩‍👩‍👧 **|é👍🏽|** b"),
    ("a | b", "a **|** b"),
    ("|", "**|**"),
    ("_wo|rd_", "**_wo|rd_**"),
    ("*a wo|rd*", "*a **wo|rd***"),
    ("|one\ntwo|", "**|one**\n**two|**"),
    ("- |one\n  - [ ] two\n\n> 1. three|", "- **|one**\n  - [ ] **two**\n\n> 1. **three|**"),
    ("# Ti|tle", "# **Ti|tle**"),
])
func boldAndBack(plain: String, styled: String) {
    #expect(bold(plain) == styled)
    #expect(bold(styled) == plain)
}

@Test func stylesCombine() {
    #expect(italic("**wo|rd**") == "***wo|rd***")
    #expect(italic("***wo|rd***") == "**wo|rd**")
    #expect(bold("***wo|rd***") == "*wo|rd*")
    #expect(italic("**|**") == "***|***")
    #expect(bold("***|***") == "*|*")
    #expect(italic("_a wo|rd_") == "a wo|rd")
    // The caret's style covers more than the word, also over several lines.
    #expect(bold("**one tw|o\nthree**") == "one tw|o\nthree")
    #expect(bold("|**one**|") == "|one|")
    // Styles end at an empty line.
    #expect(bold("**a\n|\nb**") == "**a\n**|**\nb**")
    // Styled parts become one, and only what isn't styled yet changes.
    #expect(bold("|a **b** c|") == "**|a b c|**")
    #expect(bold("**one** t|wo") == "**one** **t|wo**")
    #expect(bold("|**one**\ntwo|") == "|**one**\n**two|**")
    // Nothing is cut in two.
    #expect(bold("*a |b* c|") == "***a |b* c|**")
    #expect(bold("`a wo|rd`") == "**`a wo|rd`**")
    // Not marks.
    #expect(bold(#"\**wo|rd\**"#) == #"\****wo|rd**\**"#)
    #expect(italic("snake_ca|se_name") == "*snake_ca|se_name*")
    #expect(bold("|  \n  |") == nil)
}

@Test func links() {
    #expect(link("a wo|rd b") == "a [word](|) b")
    #expect(link("a |two words| b") == "a [two words](|) b")
    #expect(link("a [word](|) b") == "a word| b")
    #expect(link("a [two w|ords](https://a.b/c_(d)) b") == "a two w|ords b")
    #expect(link("a | b") == "a [|]() b")
    #expect(link("a [|]() b") == "a | b")
    #expect(link("see https://exam|ple.com now") == "see [|](https://example.com) now")
    #expect(link("(https://exam|ple.com/a_(b)).") == "([|](https://example.com/a_(b))).")
    #expect(link("exam|ple.com") == "[example.com](|)")
    // Nothing is cut in two, and code stays code.
    #expect(link("**one |two** three|") == "[**one two** three](|)")
    #expect(link("`[a|](b)`") == "[`[a](b)`](|)")
    #expect(link("![a wo|rd](b.png)") == "![a [word](|)](b.png)")
    #expect(link("|a\nb|") == nil)
}

@Test(arguments: [
    ("- one|", "- one\n- |"),
    ("- one |two", "- one \n- |two"),
    ("* a\n  * 👍🏽|\n* b", "* a\n  * 👍🏽\n  * |\n* b"),
    ("9. nine|", "9. nine\n10. |"),
    ("   2) b|", "   2) b\n   3) |"),
    ("- [x] done|", "- [x] done\n- [ ] |"),
    ("> quote|", "> quote\n> |"),
    ("> > - a|", "> > - a\n> > - |"),
    ("- |one| two", "- \n- | two"),
    // An empty item ends the list, and the quote after it.
    ("- one\n- |", "- one\n|"),
    ("- a\n  - [ ] |\n- b", "- a\n|\n- b"),
    ("> - |", "> |"),
    ("> |", "|"),
])
func returnContinuesLists(before: String, after: String) {
    #expect(newline(before) == after)
}

@Test func tasksAreCheckedInTheirLine() {
    let text = "- [ ] a\r\n  * [x] 👍🏽 b\r\n> - [X] c\r\n- d [ ]\r\n"
    #expect(MarkdownEditing.togglingTask(onLine: 1, in: text) == text.replacing("[ ] a", with: "[x] a"))
    #expect(MarkdownEditing.togglingTask(onLine: 2, in: text) == text.replacing("[x]", with: "[ ]"))
    #expect(MarkdownEditing.togglingTask(onLine: 3, in: text) == text.replacing("[X]", with: "[ ]"))
    // Below other markers, which have a box too.
    for text in ["- - [ ] a", "1. - [ ] a", "- > * [ ] a"] {
        #expect(MarkdownEditing.togglingTask(onLine: 1, in: text) == text.replacing("[ ]", with: "[x]"))
    }
    for line in [0, 4, 5, 9] { #expect(MarkdownEditing.togglingTask(onLine: line, in: text) == nil) }
}

/// Tab, and Shift-Tab back.
@Test(arguments: [
    ("- a\n- |", "- a\n  - |"),
    ("- a\n  - b\n  - 👍🏽|", "- a\n  - b\n    - 👍🏽|"),
    ("- a\n  - b\n- |c", "- a\n  - b\n  - |c"),
    ("1. a\n2. b|", "1. a\n   1. b|"),
    ("1. a\n   1. b\n2. c|", "1. a\n   1. b\n   2. c|"),
    ("- [ ] a\n- [ ] |", "- [ ] a\n  - [ ] |"),
    ("> - a\n> - |", "> - a\n>   - |"),
    ("- a\n\t- b\n- |", "- a\n\t- b\n\t- |"),
    ("- a\n\t- b\n\t- |", "- a\n\t- b\n\t\t- |"),
    // What is below an item and all selected items move along.
    ("- a\n- b|\n  - c\n\n  text\n- d", "- a\n  - b|\n    - c\n\n    text\n- d"),
    ("- a\n- |b\n- c|\n- d", "- a\n  - |b\n  - c|\n- d"),
])
func tabMovesListItems(before: String, after: String) {
    #expect(run(before) { MarkdownEditing.movingItem(deeper: true, in: $0, selection: $1) } == after)
    #expect(run(after) { MarkdownEditing.movingItem(deeper: false, in: $0, selection: $1) } == before)
}

@Test func listItemsStayNested() {
    func tab(_ text: String, deeper: Bool = true) -> String? { run(text) { MarkdownEditing.movingItem(deeper: deeper, in: $0, selection: $1) } }
    // Only one level below the item above.
    for text in ["- |a", "- a\n  - |b", "text\n- |a", "- a\n\ntext\n\n- |b"] { #expect(tab(text) == text) }
    #expect(tab("- |a", deeper: false) == "- |a")
    // The item joins the list it moves to.
    #expect(tab("1. a\n   - b|\n     - c", deeper: false) == "1. a\n2. b|\n   - c")
    #expect(tab("te|xt") == nil && tab("te|xt", deeper: false) == nil)
}

@Test(arguments: ["text|", "|- one", "-| one", "- - -|", "-one|", "", "1.5|", "**bold**|"])
func returnIsPlainElsewhere(text: String) {
    #expect(newline(text) == nil)
}
