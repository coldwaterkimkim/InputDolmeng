import AppKit
import ApplicationServices

// These are local AX references with impossible PIDs, used only as dictionary
// keys. The fixture implements every AX operation. No app, TIS or permission UI.
let app = AXUIElementCreateApplication(900001)
let editor = AXUIElementCreateApplication(900002)
let second = AXUIElementCreateApplication(900003)
let viewport = AXUIElementCreateApplication(900004)
let paragraph = AXUIElementCreateApplication(900005)
let container = AXUIElementCreateApplication(900006)
let overlay = AXUIElementCreateApplication(900007)

func value<T>(_ x: T, _ type: AXValueType) -> AXValue {
    var copy = x
    return withUnsafePointer(to: &copy) { AXValueCreate(type, $0)! }
}
func selection(_ at: Int, _ length: Int = 0) -> AXValue {
    value(CFRange(location: at, length: length), .cfRange)
}
func markers(_ start: UInt8, _ end: UInt8) -> AXTextMarkerRange {
    func marker(_ b: UInt8) -> AXTextMarker {
        var byte = b
        return AXTextMarkerCreate(nil, &byte, 1)
    }
    return AXTextMarkerRangeCreate(nil, marker(start), marker(end))
}
func rect(_ x: CGFloat, _ y: CGFloat, _ h: CGFloat, width: CGFloat = 0) -> CGRect {
    CGRect(x: x, y: y, width: width, height: h)
}

final class Fixture: CaretAccessibility {
    var attrs = [AXUIElement: [String: CFTypeRef]]()
    var glyphs = [Int: CGRect]()
    var caret: CGRect?
    var markerBox: CGRect?
    var markerElement: AXUIElement?
    var markerLength: Int?
    var first: AXUIElement?
    var hitElement: AXUIElement?
    var hitPoints = [CGPoint]()
    var revision: UInt32 = 0
    var scrollReads = 0
    var writable = false
    var calls = 0
    var geometryQueries = 0
    var batchFailure = false
    var afterMissingBounds: (() -> Void)?

    override init() {
        super.init()
        attrs[app] = [kAXFocusedUIElementAttribute: editor]
        for e in [editor, second] {
            attrs[e] = [kAXRoleAttribute: kAXTextAreaRole as NSString, kAXEnabledAttribute: NSNumber(value: true),
                        "AXEditable": NSNumber(value: true), kAXParentAttribute: viewport]
            frame(e, rect(182, 119, 384, width: 524))
        }
        attrs[viewport] = [kAXRoleAttribute: kAXScrollAreaRole as NSString]
        frame(viewport, rect(182, 119, 407, width: 541))
        attrs[paragraph] = [kAXSubroleAttribute: "AXEmptyGroup" as NSString, kAXParentAttribute: editor]
        set(0, count: 0)
    }

    func frame(_ e: AXUIElement, _ box: CGRect) {
        attrs[e]![kAXPositionAttribute] = value(box.origin, .cgPoint)
        attrs[e]![kAXSizeAttribute] = value(box.size, .cgSize)
    }
    func set(_ location: Int, count: Int, length: Int = 0, field: AXUIElement = editor) {
        attrs[field]![kAXSelectedTextRangeAttribute] = selection(location, length)
        attrs[field]![kAXNumberOfCharactersAttribute] = NSNumber(value: count)
    }

    // Replay the 55-row editor where scrolling left all range and marker
    // rectangles unchanged, but hit testing eventually changed.
    func setOverflow(isBlank: Bool) -> CGRect {
        let glyph = rect(644, 1018, 19, width: 8)
        let line = rect(644, 1016, 23, width: 773)
        let caret = isBlank ? rect(644, 1016, 23) : rect(652, 1018, 19)
        let screen = rect(8, 46, 1058, width: 1694)
        frame(editor, rect(644, 97, 942, width: 773))
        frame(viewport, screen)
        attrs[editor]![kAXParentAttribute] = container
        attrs[container] = [kAXRoleAttribute: kAXGroupRole as NSString, kAXParentAttribute: viewport]
        frame(container, rect(631, 737, 350, width: 810))
        attrs[overlay] = [kAXSubroleAttribute: "AXEmptyGroup" as NSString]
        frame(overlay, screen)
        frame(paragraph, isBlank ? line : glyph)
        set(55, count: 55)
        attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(0, 55)
        attrs[editor]!["AXSelectedTextMarkerRange"] = markers(55, 55)
        markerElement = paragraph
        markerBox = isBlank ? line : caret
        return caret
    }

    override func configure(_ e: AXUIElement) {}
    override func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        precondition(name != kAXValueAttribute && name != kAXSelectedTextAttribute)
        calls += 1
        return attrs[e]?[name]
    }
    override func attributes(_ e: AXUIElement, _ names: [String]) -> [CFTypeRef]? {
        precondition(!names.contains(kAXValueAttribute) && !names.contains(kAXSelectedTextAttribute))
        calls += 1
        guard !batchFailure else { return nil }
        // AXCopyMultiple returns an error AXValue for unsupported attributes.
        return names.map { attrs[e]?[$0] ?? value(AXError.attributeUnsupported, .axError) }
    }
    override func writable(_ e: AXUIElement, _ name: String) -> Bool { writable }
    override func firstChild(_ e: AXUIElement) -> AXUIElement? { first }
    override func scrollCount() -> UInt32 {
        scrollReads += 1
        return revision
    }
    override func hit(_ e: AXUIElement, at point: CGPoint) -> AXUIElement? {
        precondition(e == app)
        hitPoints.append(point)
        calls += 1
        return hitElement
    }
    override func parameter(_ e: AXUIElement, _ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
        calls += 1
        switch name {
        case "AXUIElementForTextMarker": return markerElement
        case "AXLengthForTextMarkerRange": return markerLength.map(NSNumber.init(value:))
        case "AXBoundsForTextMarkerRange": return markerBox.map { value($0, .cgRect) }
        case kAXBoundsForRangeParameterizedAttribute:
            geometryQueries += 1
            var r = CFRange()
            precondition(AXValueGetValue(argument as! AXValue, .cfRange, &r))
            if r.length == 0 && caret == nil, let action = afterMissingBounds {
                afterMissingBounds = nil
                action()
                return nil
            }
            return (r.length == 0 ? caret : glyphs[r.location]).map { value($0, .cgRect) }
        default: fatalError("Unexpected AX parameter \(name)")
        }
    }
}

var passed = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    guard condition() else { print("FAIL line \(line): \(name)"); exit(1) }
    passed += 1
}
func test(_ name: String, _ run: (Fixture, CaretResolver) -> Void) {
    let f = Fixture()
    let before = passed
    run(f, CaretResolver(ax: f, now: 0))
    print("PASS \(name) (\(passed - before))")
}
extension CaretResolver {
    func read(_ time: Double = 1) -> CGRect? { resolve(app: app, available: true, clock: { time }) }
    @discardableResult
    func feed(_ box: CGRect?, _ time: Double, now: Double? = nil) -> Bool {
        receive(SupplementalCaret(rect: box, sampledAt: time), now: now ?? time)
    }
}

test("TextEdit empty first line, composition, newline, following lines and scrolling") { f, p in
    f.caret = rect(192, 106, 13)
    check(p.read() == rect(192, 119, 13), "first line has no glyph")
    f.set(1, count: 1)
    f.caret = rect(202, 106, 13)
    f.glyphs[0] = rect(192, 119, 13, width: 10)
    check(p.read() == rect(202, 119, 13), "first provisional syllable")
    f.set(2, count: 2)
    f.caret = rect(192, 119, 13)
    f.glyphs[1] = rect(202, 119, 13)
    check(p.read() == rect(192, 132, 13), "trailing empty line")
    f.set(3, count: 3)
    f.caret = rect(197, 119, 13)
    f.glyphs[2] = rect(192, 132, 13, width: 5)
    check(p.read() == rect(197, 132, 13), "second line")
    f.set(0, count: 3)
    f.caret = rect(192, 106, 13)
    check(p.read() == rect(192, 119, 13), "up to first line")
    f.frame(editor, rect(182, -43, 546, width: 524))
    f.caret = rect(199, 477, 13)
    f.set(83, count: 83)
    f.glyphs[82] = rect(192, 490, 13, width: 7)
    check(p.read() == rect(199, 490, 13), "after scrolling")
    f.frame(editor, rect(182, 119, 546, width: 524))
    f.caret = rect(199, 639, 13)
    f.glyphs[82] = rect(192, 652, 13, width: 7)
    p.feed(rect(199, 490, 13), 1.1)
    check(p.read(1.2) == nil, "out of scroll area hides even with valid IMK sample")
}

// Captured with an isolated AppKit wrapping title. AX gives an empty
// insertion range one line above the first painted glyph, inset in the cell.
func emptyTitle(_ f: Fixture) {
    f.attrs[editor]![kAXRoleAttribute] = kAXTextFieldRole as NSString
    f.frame(editor, rect(645, 338, 110, width: 220))
    f.frame(viewport, rect(610, 229, 312, width: 490))
    f.caret = rect(652, 324, 19)
}

test("empty wrapping title, IME, second line and return to empty") { f, p in
    emptyTitle(f)
    let first = rect(652, 343, 19)
    check(p.read() == first, "empty first line with interior padding")
    p.feed(rect(652, 362, 19), 1.1)
    check(p.read(1.2) == first && p.read(11) == first, "no dependency on helper or active typing")
    let before = f.calls
    check(p.read(12) == first && f.calls - before == 5, "no additional idle AX requests")
    f.set(1, count: 1)
    f.caret = rect(666, 324, 19)
    f.glyphs[0] = rect(652, 343, 19, width: 14)
    check(p.read(13) == rect(666, 343, 19), "composition uses actual glyph")
    f.set(34, count: 34)
    f.caret = rect(725, 343, 19)
    f.glyphs[33] = rect(717, 362, 19, width: 8)
    check(p.read(14) == rect(725, 362, 19), "wrapped end of line two")
    f.set(0, count: 0)
    f.caret = first
    check(p.read(15) == first, "a correct insertion must never be shifted")
    f.caret = rect(652, 324, 19)
    check(p.read(16) == first, "empty again after clearing")
    f.frame(editor, rect(645, 338, 92, width: 220))
    f.caret = rect(652, 321, 24)
    check(p.read(17) == rect(652, 345, 24), "uses line height, including different padding")
}

test("inset rule preserves verified zero-length ranges and the existing edge tolerance") { f, p in
    emptyTitle(f)
    f.attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(0)
    f.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(0)] as NSArray
    check(p.read() == rect(652, 343, 19), "empty visible range and selection agree")
    f.caret = rect(652, 328, 19)
    check(p.read(2) == f.caret, "center already within the original edge tolerance")
    f.attrs[editor]![kAXRoleAttribute] = kAXTextAreaRole as NSString
    f.caret = rect(652, 320, 19)
    check(p.read(3) == rect(652, 339, 19), "text area with one-point error retains its existing correction")
}

test("line break as the very first character in a wrapping title") { f, p in
    emptyTitle(f)
    check(p.read() == rect(652, 343, 19), "initially empty")
    f.set(1, count: 1)
    f.caret = rect(652, 343, 19)
    f.glyphs[0] = rect(652, 343, 19)
    check(p.read(2) == rect(652, 362, 19), "a zero-width newline still advances one row")
    f.frame(viewport, rect(645, 338, 24, width: 220))
    check(p.read(2.1) == nil, "never move back to the first row when the second row is clipped")
    f.frame(viewport, rect(610, 229, 312, width: 490))
    check(p.read(2.2) == rect(652, 362, 19), "return to the complete field")
    f.set(1, count: 2)
    check(p.read(2.3) == f.caret, "an interior insertion does not inherit the empty-field correction")
    f.attrs[app]![kAXFocusedUIElementAttribute] = second
    f.set(1, count: 1, field: second)
    check(p.read(3) == f.caret, "do not carry the correction to another editor")
}

test("a rejected inset must not set the following line convention") { f, p in
    emptyTitle(f)
    f.frame(viewport, rect(645, 340, 108, width: 220))
    check(p.read() == nil, "top clipped")
    f.frame(viewport, rect(610, 229, 312, width: 490))
    f.set(1, count: 1)
    f.caret = rect(652, 343, 19)
    check(p.read(2) == f.caret, "no prior verified line correction")
}

test("no inferred line in ambiguous, clipped or ineligible fields") { _, _ in
    let cases: [(String, (Fixture) -> Void)] = [
        ("ordinary text area", { $0.attrs[editor]![kAXRoleAttribute] = kAXTextAreaRole as NSString }),
        ("search", { $0.attrs[editor]![kAXSubroleAttribute] = kAXSearchFieldSubrole as NSString }),
        ("secure", { $0.attrs[editor]![kAXSubroleAttribute] = kAXSecureTextFieldSubrole as NSString }),
        ("single row", { $0.frame(editor, rect(645, 338, 30, width: 220)) }),
        ("one line plus padding", { $0.frame(editor, rect(645, 338, 42, width: 220)) }),
        ("partially scrolled", { $0.frame(viewport, rect(645, 340, 108, width: 220)) }),
        ("half-point clipped", { $0.frame(viewport, rect(645, 338.5, 110, width: 220)) }),
        ("clipped bottom", { $0.frame(viewport, rect(645, 330, 116, width: 220)) }),
        ("unknown ancestor frame", { $0.attrs[viewport]![kAXSizeAttribute] = nil }),
        ("missing character count", { $0.attrs[editor]![kAXNumberOfCharactersAttribute] = nil }),
        ("missing selection", { $0.attrs[editor]![kAXSelectedTextRangeAttribute] = nil }),
        ("conflicting selection", { $0.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(1)] as NSArray }),
        ("nonempty selection", { $0.set(0, count: 0, length: 1) }),
        ("out-of-range index", { $0.set(1, count: 0) }),
        ("nonempty text", { $0.set(0, count: 1) }),
        ("unexpected visible range", { $0.attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(1) }),
        ("visible text despite zero count", { $0.attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(0, 1) }),
        ("above field", { $0.caret = rect(652, 310, 19) }),
        ("outside x", { $0.caret = rect(640, 324, 19) }),
        ("painted width", { $0.caret = rect(652, 324, 19, width: 2) }),
        ("focus lost", { $0.attrs[app]![kAXFocusedUIElementAttribute] = nil })
    ]
    for (name, alter) in cases {
        let f = Fixture()
        emptyTitle(f)
        let p = CaretResolver(ax: f, now: 0)
        check(p.read() == rect(652, 343, 19), "establish empty field")
        alter(f)
        check(p.read(2) == nil, name)
    }
    let f = Fixture()
    emptyTitle(f)
    f.attrs[editor]![kAXParentAttribute] = nil
    check(CaretResolver(ax: f, now: 0).read() == nil, "no clipping ancestor at focus")
}

test("native search field, horizontal scroll and different fonts") { f, p in
    f.attrs[editor]![kAXRoleAttribute] = kAXTextFieldRole as NSString
    f.attrs[editor]![kAXSubroleAttribute] = kAXSearchFieldSubrole as NSString
    f.frame(editor, rect(618, 53, 38, width: 226))
    f.frame(viewport, rect(8, 46, 843, width: 1058))
    f.caret = rect(651, 48, 16)
    check(p.read() == rect(651, 64, 16), "empty search")
    f.set(2, count: 2)
    f.caret = rect(665, 48, 16)
    check(p.read() == rect(665, 64, 16), "glyph missing during commit")
    f.set(34, count: 34)
    f.caret = rect(799, 48, 16)
    f.glyphs[33] = rect(890, 64, 16, width: 6)
    check(p.read() == rect(799, 64, 16), "scrolled glyph has different x")
    f.caret = rect(799, 64, 16)
    check(p.read() == rect(799, 64, 16), "already correct y is preserved")
    f.caret = rect(900, 48, 16)
    check(p.read() == nil, "horizontal clipping")
    f.frame(editor, rect(210, 100, 50, width: 340))
    f.caret = rect(220, 92, 22)
    check(p.read() == rect(220, 114, 22), "measured rather than fixed offset")
}

test("same focus changes eligibility, permission and security") { f, p in
    f.caret = rect(230, 140, 15)
    f.attrs[editor]!["AXEditable"] = false as NSNumber
    check(p.read() == nil, "not yet editable")
    check(p.nextInterval(moving: false) == 0.25, "check delayed controls")
    f.attrs[editor]!["AXEditable"] = true as NSNumber
    check(p.read() == f.caret, "same editor becomes writable")
    f.attrs[editor]![kAXEnabledAttribute] = false as NSNumber
    check(p.read() == nil, "same editor disabled")
    f.attrs[editor]![kAXEnabledAttribute] = true as NSNumber
    check(p.read() == f.caret, "same editor reenabled")
    f.attrs[editor]![kAXSubroleAttribute] = kAXSecureTextFieldSubrole as NSString
    check(p.read() == nil, "same editor secure")
    f.attrs[editor]![kAXSubroleAttribute] = nil
    f.attrs[editor]!["AXEditable"] = nil
    check(p.read() == nil, "read-only without editable attribute")
    f.writable = true
    check(p.read() == f.caret, "writability changed")
    f.writable = false
    check(p.read() == nil, "writability revoked")
    let calls = f.calls
    check(p.resolve(app: app, available: false, clock: { 3 }) == nil && calls == f.calls, "no calls when secure or untrusted")
    f.writable = true
    check(p.read(4) == f.caret, "restored without refocus")
    f.batchFailure = true
    check(p.read(5) == nil, "unreadable state")
}

test("editable ancestor never overrides a protected or disabled element") { f, p in
    f.caret = rect(225, 169, 19)
    f.attrs[app]![kAXFocusedUIElementAttribute] = second
    f.attrs[second]!["AXEditableAncestor"] = editor
    check(p.read() == f.caret && p.editor == editor, "ancestor")
    f.attrs[second]![kAXSubroleAttribute] = kAXSecureTextFieldSubrole as NSString
    check(p.read() == nil, "protected child")
    f.attrs[second]![kAXSubroleAttribute] = nil
    f.attrs[editor]![kAXSubroleAttribute] = kAXSecureTextFieldSubrole as NSString
    check(p.read() == nil, "protected ancestor")
    f.attrs[editor]![kAXSubroleAttribute] = nil
    f.attrs[second]![kAXEnabledAttribute] = false as NSNumber
    check(p.read() == nil, "disabled child")
}

test("Chrome initial focus, asynchronous geometry and IMK timing") { f, p in
    let box = rect(288, 254, 22)
    f.attrs[app]![kAXFocusedUIElementAttribute] = nil
    check(p.read(1) == nil, "no focus")
    check(p.nextInterval(moving: true) == 0.032, "fast interval even without an editor")
    check(p.nextInterval(moving: false) == 1.2, "slow idle interval")
    p.focusWillChange(at: 1.01)
    check(p.feed(box, 1.02), "first IMK sample wakes unresolved AX")
    f.attrs[app]![kAXFocusedUIElementAttribute] = editor
    f.caret = .zero
    check(p.read(1.04) == box, "retain first sample after focus notification")
    check(!p.feed(box, 1.08), "same coordinates need no extra IPC")
    check(!p.feed(rect(325, 254, 22), 1.03), "reject out-of-order sample")
    check(!p.feed(rect(357, 254, 22), 2, now: 1.09), "reject future sample")
    check(p.read(1.10) == box, "rejected sample cannot suppress valid one")
    check(p.read(2.10) == nil, "stale after one second")
    check(p.feed(box, 2.12) && p.read(2.13) == box, "resume after expiry even at same coordinates")
    check(p.feed(nil, 2.14) && p.read(2.16) == nil, "disconnect retracts")
    check(!p.feed(box, 2.13) && p.read(2.17) == nil, "late pre-disconnect sample rejected")
    p.feed(box, 2.18)
    f.set(0, count: 0, field: second)
    f.attrs[app]![kAXFocusedUIElementAttribute] = second
    check(p.read(2.19) == nil, "no carryover into overlapping editor")
    check(!p.feed(box, 2.185), "pre-focus sample")
    p.feed(box, 2.21)
    check(p.read(2.22) == box, "sample for current editor")
    check(p.resolve(app: app, available: false, clock: { 2.23 }) == nil, "secure input withdraws IMK")
    check(p.read(2.25) == nil, "secure boundary discards sample")
    f.attrs[second]![kAXSelectedTextRangeAttribute] = nil
    f.attrs[second]![kAXSelectedTextRangesAttribute] = [selection(0)] as NSArray
    p.feed(box, 2.26)
    check(p.read(2.27) == box, "range list can independently prove collapse")
    f.attrs[second]![kAXSelectedTextRangesAttribute] = [selection(0), selection(0)] as NSArray
    check(p.read(2.28) == nil, "multiple insertions hidden")
}

test("strict supplemental viewport and geometry") { f, p in
    let box = rect(250, 143, 18)
    check(p.read() == nil, "no IMK")
    for (i, invalid) in [rect(250, 143, 18, width: 200), rect(250, 143, -1),
                         rect(250, 143, 18, width: -2), rect(.nan, 143, 18),
                         rect(250, 143, .infinity), rect(250, 143, 2000), rect(130, 143, 18)].enumerated() {
        let t = Double(i) + 2
        p.feed(invalid, t)
        check(p.read(t) == nil, "invalid geometry \(i)")
    }
    f.attrs[viewport]![kAXSizeAttribute] = nil
    p.feed(box, 10)
    check(p.read(10) == nil, "missing clip")
    f.frame(viewport, rect(182, 160, 280, width: 524))
    check(p.read(10.1) == nil, "outside scroll clip")
    f.frame(viewport, rect(182, 119, 300, width: 524))
    p.feed(box, 10.2)
    check(p.read(10.2) == box, "visible fresh geometry")
    f.frame(editor, rect(182, 111, 390, width: 524))
    check(p.read(10.3) == nil, "layout change invalidates stale sample")
}

test("selection, marked text and focused marker-only editors") { f, p in
    f.caret = rect(220, 150, 18)
    f.set(1, count: 3, length: 1)
    check(p.read() == nil, "selected text")
    let valid = rect(240, 150, 18)
    p.feed(valid, 1.1)
    check(p.read(1.11) == nil, "IMK does not bypass selection")
    f.attrs[editor]!["AXTextInputMarkedTextMarkerRange"] = markers(1, 2)
    f.markerBox = rect(232, 150, 18)
    check(p.read(1.12) == f.markerBox, "use marked end only")
    f.attrs[editor]!["AXTextInputMarkedTextMarkerRange"] = nil
    f.attrs[editor]![kAXSelectedTextRangeAttribute] = nil
    f.attrs[editor]!["AXSelectedTextMarkerRange"] = markers(3, 4)
    f.markerLength = 1
    check(p.read(1.13) == nil, "marker selection")
    f.markerLength = 0
    check(p.read(1.14) == f.markerBox, "two affinities, same position")
    f.attrs[editor]!["AXSelectedTextMarkerRange"] = markers(3, 3)
    f.markerLength = nil
    check(p.read(1.15) == f.markerBox, "marker-only collapsed")
    f.attrs[editor]!["AXSelectedTextMarkerRange"] = nil
    p.feed(valid, 1.16)
    check(p.read(1.17) == nil, "no proof of collapse")
}

test("empty ProseMirror line, marker geometry and clipping") { f, p in
    f.attrs[editor]!["AXSelectedTextMarkerRange"] = markers(2, 2)
    f.markerElement = editor
    f.first = paragraph
    f.markerBox = rect(210, 140, 23, width: 434)
    f.frame(paragraph, rect(210, 140, 23, width: 434))
    check(p.read() == rect(210, 140, 23), "empty first paragraph anchored to root")
    p.feed(rect(210, 142, 19), 1.1)
    check(p.read(1.1) == rect(210, 142, 19), "prefer fresh IMK on the same row")
    f.markerBox = rect(241, 142, 19)
    f.set(3, count: 3)
    check(p.read(1.2) == f.markerBox, "valid text marker wins")
    f.markerElement = paragraph
    f.markerBox = rect(210, 163, 23, width: 434)
    f.frame(paragraph, rect(210, 163, 23, width: 434))
    f.set(4, count: 4)
    check(p.read(1.3) == rect(210, 165, 19), "trailing paragraph uses measured height")
    p.feed(rect(241, 142, 19), 1.4)
    check(p.read(1.4) == rect(210, 165, 19), "helper on previous line cannot override line box")
    f.frame(paragraph, rect(210, 560, 23, width: 434))
    check(p.read(1.5) == nil, "out-of-view paragraph rejects old visible sample")
    f.frame(paragraph, rect(210, 163, 23, width: 434))
    check(p.read(1.6) == rect(210, 165, 19), "paragraph returned")
}

test("ordinary browser, native and WebKit coordinates stay intact") { f, p in
    f.caret = rect(221, 210, 22)
    f.glyphs[0] = rect(210, 210, 22, width: 11)
    f.glyphs[1] = rect(221, 232, 22, width: 9)
    f.set(1, count: 2)
    check(p.read() == f.caret, "soft wrap keeps matching current row")
    f.glyphs[0] = rect(477, 232, 22, width: 11)
    f.glyphs[1] = rect(238, 232, 22, width: 9)
    check(p.read() == f.caret, "unmatched edges")
    f.caret = rect(221, 210, 22, width: 3)
    f.glyphs[0] = rect(211, 232, 22, width: 11)
    let queries = f.geometryQueries
    check(p.read() == f.caret && f.geometryQueries == queries + 1, "WebKit needs no neighbor lookup")
    f.caret = rect(221, 590, 22, width: 3)
    p.feed(rect(240, 200, 18), 1.3)
    check(p.read(1.4) == nil, "offscreen known geometry")
}

test("session startup and a verified empty field lacking AX positions") { f, p in
    let box = rect(223, 154, 20)
    f.attrs[editor]![kAXSelectedTextRangeAttribute] = nil
    check(!p.feed(box, -0.1), "reject previous session")
    check(p.feed(box, 0.01), "sample captured during observer setup")
    check(p.read(0.08) == box, "sample is not lost before first refresh")
    f.attrs[editor]![kAXNumberOfCharactersAttribute] = nil
    check(p.read(0.1) == nil, "unknown content needs a collapsed selection")
    f.attrs[editor]![kAXNumberOfCharactersAttribute] = NSNumber(value: 0)
    check(p.read(0.11) == nil, "no revival of pre-selection sample")
    p.feed(box, 0.12)
    f.attrs[editor]!["AXProtectedContent"] = true as NSNumber
    check(p.read(0.13) == nil, "protected content")
    f.attrs[editor]!["AXProtectedContent"] = false as NSNumber
    check(p.read(0.14) == nil, "no revival of protected sample")
    p.feed(box, 0.15)
    check(p.read(0.16) == box, "fresh after protection")
    p.focusWillChange(at: 0.2)
    check(p.read(0.21) == nil, "same AX element but different window")
}

test("stale sample after marker-only scroll and invalid range metadata") { f, p in
    let box = rect(310, 181, 17)
    f.attrs[editor]![kAXSelectedTextRangeAttribute] = nil
    f.attrs[editor]!["AXSelectedTextMarkerRange"] = markers(1, 1)
    p.feed(box, 0.1)
    check(p.read(0.11) == box, "marker-only proof of insertion")
    f.frame(editor, rect(182, 109, 384, width: 524))
    check(p.read(0.12) == nil, "discard old sample on scroll without numeric index")
    f.set(1, count: 3, length: 1)
    f.attrs[editor]!["AXTextInputMarkedTextMarkerRange"] = markers(3, 3)
    f.markerBox = box
    check(p.read(0.13) == nil, "zero-width marked range is no composition")
    f.set(0, count: 1)
    f.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(0, 1)] as NSArray
    check(p.read(0.14) == nil, "conflicting selection wins over insertion")
    f.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(-1)] as NSArray
    check(p.read(0.15) == nil, "invalid range list")
}

test("delayed focus lookup has a bounded wait and never revives old coordinates") { f, p in
    check(CaretAccessibility.applicationTimeout == 0.30, "allow the measured 209–211 ms application replies")
    let box = rect(223, 154, 20)
    p.feed(box, 1.01)
    check(p.read(1.02) == box, "valid initial geometry")
    f.attrs[app]![kAXFocusedUIElementAttribute] = nil
    check(p.read(1.33) == nil, "missing focused-element reply still withdraws immediately")
    f.attrs[app]![kAXFocusedUIElementAttribute] = editor
    check(p.read(1.34) == nil, "return of original field does not restore previous geometry")
    p.feed(box, 1.35)
    check(p.read(1.36) == box, "fresh report after refocus")
}

test("helper corroboration on an ambiguous trailing line") { f, p in
    f.caret = rect(230, 170, 15)
    f.set(4, count: 4)
    check(p.read() == f.caret, "unconfirmed caret retains current geometry")
    check(p.feed(rect(230, 185, 15), 1.05), "helper wakes unverified line")
    check(p.read(1.06) == rect(230, 185, 15), "same x, one measured line below")
    p.feed(rect(290, 185, 15), 1.1)
    check(p.read(1.11) == f.caret, "different x cannot establish offset")
    p.feed(rect(230, 185, 20), 1.15)
    check(p.read(1.16) == f.caret, "different height cannot establish offset")
    p.feed(rect(230, 230, 15), 1.2)
    check(p.read(1.21) == f.caret, "distant helper cannot make the badge jump")
    p.feed(rect(230, 185, 15), 1.25)
    f.set(3, count: 4)
    check(p.read(1.26) == f.caret, "prior position cannot establish offset")
    f.caret = rect(230, 104, 15)
    p.feed(rect(230, 119, 15), 1.27)
    check(p.read(1.28) == nil, "a visible helper does not override an off-screen row")
}

test("AX polling remains bounded in a stationary editor") { f, p in
    f.caret = rect(230, 135, 15)
    check(p.read() == f.caret, "stationary field")
    let before = f.calls
    for _ in 0..<100 { _ = p.read() }
    check(f.calls - before == 500, "five AX operations per sample for a direct editor and one clipping viewport")
    check(p.nextInterval(moving: false) == 0.25, "idle editing interval")
    check(p.scrollLayoutDelay() == nil && f.scrollReads == 0, "ordinary geometry never checks wheel activity")
    check(p.scrollObservationTarget(previous: nil) == nil, "no extra AX registrations for ordinary editors")
}

test("empty Chromium editor duplicate focus stays visible until original expiry") { f, p in
    f.attrs[app]![kAXFocusedWindowAttribute] = viewport
    f.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(0)] as NSArray
    f.attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(0)
    f.caret = .zero
    let box = rect(288, 254, 22)
    p.focusWillChange(at: 1.044, windowChanged: false)
    check(p.read(1.046) == nil, "before IMK")
    p.feed(box, 1.18)
    check(p.read(1.182) == box, "initial sample")
    p.focusWillChange(at: 1.202, windowChanged: false)
    check(p.read(1.214) == box, "same focus on duplicate notification")
    check(p.read(1.58) == box, "steady through the old 375 ms gap")
    p.focusWillChange(at: 2.179, windowChanged: false)
    check(p.read(2.181) == nil, "notification never renews timestamp")
    p.feed(box, 2.20)
    p.focusWillChange(at: 2.205, windowChanged: true)
    check(p.read(2.21) == nil, "explicit window notification always withdraws")
    p.feed(box, 2.22)
    check(p.read(2.23) == box, "fresh sample after a window event")
    p.focusWillChange(at: 2.24, windowChanged: false)
    p.focusWillChange(at: 2.25, windowChanged: false)
    check(p.read(2.26) == nil, "batched focus changes may have left and reentered this field")
    check(!p.feed(box, 2.245), "reject a sample between batched events")
}

test("reject duplicate when focus, selection, geometry or security evidence changes") { _, _ in
    let box = rect(288, 254, 22)
    let changes: [(String, (Fixture) -> Void)] = [
        ("different window", { $0.attrs[app]![kAXFocusedWindowAttribute] = second }),
        ("no window", { $0.attrs[app]![kAXFocusedWindowAttribute] = nil }),
        ("distinct editor", { f in
            f.set(0, count: 0, field: second)
            f.attrs[app]![kAXFocusedUIElementAttribute] = second
        }),
        ("read-only", { $0.attrs[editor]!["AXEditable"] = false as NSNumber }),
        ("secure", { $0.attrs[editor]![kAXSubroleAttribute] = kAXSecureTextFieldSubrole as NSString }),
        ("ordinary selection", { $0.set(0, count: 1, length: 1) }),
        ("inconsistent ranges", { $0.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(1)] as NSArray }),
        ("multiple ranges", { $0.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(0), selection(0)] as NSArray }),
        ("text changed", { $0.set(0, count: 1) }),
        ("index moved", { $0.set(1, count: 1) }),
        ("caret unknown", { $0.attrs[editor]![kAXSelectedTextRangeAttribute] = nil }),
        ("scrolled", { $0.frame(editor, rect(182, 90, 384, width: 524)) }),
        ("different viewport", { $0.frame(viewport, rect(182, 100, 437, width: 541)) }),
        ("missing clip", { $0.attrs[viewport]![kAXSizeAttribute] = nil }),
        ("visible range changed", { $0.attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(1) }),
        ("invalid visible range", { $0.attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(-1) })
    ]
    for (label, change) in changes {
        let f = Fixture(), p = CaretResolver(ax: f, now: 0)
        f.attrs[app]![kAXFocusedWindowAttribute] = viewport
        f.attrs[editor]![kAXVisibleCharacterRangeAttribute] = selection(0)
        p.feed(box, 1.01)
        check(p.read(1.02) == box, "initial sample before " + label)
        p.focusWillChange(at: 1.03, windowChanged: false)
        change(f)
        check(p.read(1.04) == nil, "rejected duplicate with " + label)
    }
}

test("search geometry is re-read once with proof of stable selection") { f, p in
    f.attrs[editor]![kAXRoleAttribute] = kAXTextFieldRole as NSString
    f.attrs[editor]![kAXSubroleAttribute] = kAXSearchFieldSubrole as NSString
    f.frame(editor, rect(618, 53, 38, width: 226))
    f.frame(viewport, rect(8, 46, 843, width: 1058))
    f.caret = rect(662, 48, 16)
    f.set(1, count: 1)
    check(p.read() == rect(662, 64, 16), "first syllable")
    f.set(2, count: 2)
    f.caret = nil
    f.afterMissingBounds = { f.caret = rect(665, 48, 16) }
    let before = f.geometryQueries
    check(p.read(1.1) == rect(665, 64, 16), "use revalidated geometry without publishing nil or previous x")
    check(f.geometryQueries == before + 2, "single retry")
    f.caret = nil
    check(p.read(1.2) == nil, "persistent missing geometry hides")
    check(p.nextInterval(moving: false) == 0.01, "brief follow-up")
    let n = f.geometryQueries
    check(p.read(1.21) == nil && f.geometryQueries == n + 1, "bounded retry")
    check(p.nextInterval(moving: false) == 0.25, "idle rate resumes")
    f.caret = rect(665, 48, 16)
    check(p.read(1.3) == rect(665, 64, 16), "new valid position")
    f.caret = nil
    f.afterMissingBounds = {
        f.set(0, count: 2, length: 2)
        f.caret = rect(665, 48, 16)
    }
    check(p.read(1.4) == nil, "selection changed during query")
    f.set(2, count: 2)
    check(p.read(1.5) == rect(665, 64, 16), "selection restored")
    f.caret = nil
    f.afterMissingBounds = {
        f.attrs[app]![kAXFocusedUIElementAttribute] = second
        f.caret = rect(665, 48, 16)
    }
    check(p.read(1.6) == nil, "focus moved during query")
}

test("search retry never draws after loss of validation") { _, _ in
    let changes: [(String, (Fixture) -> Void)] = [
        ("protected", { $0.attrs[editor]!["AXProtectedContent"] = true as NSNumber }),
        ("disabled", { $0.attrs[editor]![kAXEnabledAttribute] = false as NSNumber }),
        ("secure", { $0.attrs[editor]![kAXSubroleAttribute] = kAXSecureTextFieldSubrole as NSString }),
        ("multiple selections", { $0.attrs[editor]![kAXSelectedTextRangesAttribute] = [selection(2), selection(2)] as NSArray }),
        ("different index", { $0.set(1, count: 2) }),
        ("different count", { $0.set(2, count: 3) }),
        ("moved field", { $0.frame(editor, rect(200, 119, 384, width: 524)) }),
        ("missing metadata", { $0.batchFailure = true })
    ]
    for (label, change) in changes {
        let f = Fixture(), p = CaretResolver(ax: f, now: 0)
        f.attrs[editor]![kAXRoleAttribute] = kAXTextFieldRole as NSString
        f.attrs[editor]![kAXSubroleAttribute] = kAXSearchFieldSubrole as NSString
        f.set(2, count: 2)
        let box = rect(222, 154, 16, width: 1)
        f.caret = box
        check(p.read() == box, "geometry before " + label)
        f.caret = nil
        p.feed(box, 1.04)
        f.afterMissingBounds = { change(f); f.caret = box }
        check(p.read(1.05) == nil, "hide despite helper and recovered bounds after " + label)
        check(f.geometryQueries == 2, "avoid second range query after " + label)
    }
}

test("editor mounting with a single empty paragraph and no marker") { f, p in
    f.caret = .zero
    f.set(0, count: 1)
    f.first = paragraph
    f.frame(paragraph, rect(210, 140, 23, width: 434))
    check(p.read() == rect(210, 140, 23), "use own first empty paragraph")
    f.attrs[paragraph]![kAXParentAttribute] = second
    check(p.read() == nil, "unrelated child")
    f.attrs[paragraph]![kAXParentAttribute] = editor
    f.frame(paragraph, rect(210, 540, 23, width: 434))
    check(p.read() == nil, "clipped paragraph")
    f.frame(paragraph, rect(210, 140, 23, width: 434))
    f.set(1, count: 1)
    check(p.read() == nil, "cannot infer trailing position from first paragraph")
}

for isBlank in [false, true] {
    test("overflowing editor with a stale \(isBlank ? "line" : "glyph") marker") { f, p in
        let screen = rect(8, 46, 1058, width: 1694)
        let caret = f.setOverflow(isBlank: isBlank)
        f.hitElement = overlay
        check(p.read() == caret && f.hitPoints.isEmpty, "do not hit-test the first sample")
        check(p.read(1.03) == caret && p.read(1.06) == caret, "no proof without an established hit")
        f.hitElement = paragraph
        check(p.read(1.09) == caret, "establish endpoint")
        check(f.hitPoints.last == CGPoint(x: isBlank ? 645 : 651, y: 1027.5), "hit inside endpoint")
        f.hitElement = overlay
        check(p.read(1.12) == caret && p.nextInterval(moving: false) == 0.032, "one stale hit is not proof")
        f.hitElement = nil
        check(p.read(1.15) == caret, "failed hit is not proof")
        f.hitElement = overlay
        check(p.read(1.18) == caret, "nonconsecutive misses")
        p.feed(caret, 1.19)
        check(p.read(1.22) == nil, "repeated obstruction hides even when visible range and marker stay put")
        check(p.nextInterval(moving: false) == 0.25, "no fast polling after confirmation")
        f.hitElement = nil
        check(p.read(1.5) == nil, "failed hit cannot revive an obscured marker")
        f.hitElement = paragraph
        check(p.read(1.75) == caret, "confirmed return")
        f.hitElement = overlay
        check(p.read(2) == caret, "one conflicting hit")
        f.set(54, count: 55)
        check(p.read(2.03) == caret && p.read(2.06) == caret, "reset when selection moves")
        f.hitElement = paragraph
        check(p.read(2.09) == caret, "new proof")
        f.hitElement = overlay
        f.frame(overlay, rect(640, 1012, 35, width: 54))
        check(p.read(2.12) == caret && p.read(2.15) == caret, "small overlay cannot establish an obscured viewport")
        let calls = f.hitPoints.count
        f.frame(container, screen)
        check(p.read(2.18) == caret && f.hitPoints.count == calls, "no hit tests in an unclipped editor")
    }
}

test("trust edges survive startup and foreground replacement") { _, _ in
    var state = CaretMonitorState()
    state.start(trusted: true)
    let first = state.nextSession()
    check(state.accept(trusted: false, from: first), "permission revoked during startup")
    check(!state.accept(trusted: false, from: first), "deduplicated")
    let next = state.nextSession()
    check(!state.accept(trusted: true, from: first), "discard late restoration from old session")
    check(state.accept(trusted: true, from: next), "restoration seen by new worker")
    let third = state.nextSession()
    check(!state.accept(trusted: true, from: third), "switching apps is not a trust change")
    state.stop()
    check(!state.accept(trusted: false, from: third), "ignore pending callback after stop")
    state.start(trusted: false)
    let restarted = state.nextSession()
    check(!state.accept(trusted: true, from: third), "previous run cannot report new state")
    check(state.accept(trusted: true, from: restarted), "first restoration after restart")
}

test("wheel ticks only request a bounded recheck of a verified marker") { f, p in
    let caret = f.setOverflow(isBlank: false)
    f.hitElement = paragraph
    f.revision = .max
    check(p.read(1) == caret && p.read(1.1) == caret, "establish visible point")
    check(p.scrollObservationTarget(previous: nil) == editor, "only a verified overflowing field subscribes")
    for i in 1...240 {
        let time = 1.1 + Double(i) * 0.25
        guard p.read(time) == caret, p.nextInterval(moving: false) == 0.25, p.scrollLayoutDelay() == nil
        else { fatalError("stationary editor must remain visible at the idle interval") }
    }
    f.revision &+= 1
    check(p.scrollLayoutDelay() == 0.016, "layout notification after wheel wakes early, including counter wrap")
    check(p.read(61.12) == caret && p.nextInterval(moving: false) == 0.032, "first hit may lag the wheel")
    check(p.scrollLayoutDelay() == nil, "same wheel count cannot wake again")
    check(p.read(61.16) == caret && p.nextInterval(moving: false) == 0.25, "no permanent acceleration")
    f.revision &+= 1
    f.set(54, count: 55, length: 1)
    check(p.read(61.20) == nil && p.scrollLayoutDelay() == nil, "selection invalidates scroll evidence")
    check(p.scrollObservationTarget(previous: editor) == editor, "no subscription churn while selection changes")
    f.set(55, count: 55)
    check(p.read(61.25) == caret && p.read(61.3) == caret, "reestablished after selection")
    f.revision &+= 1
    let n = f.scrollReads
    check(p.resolve(app: app, available: false, clock: { 61.4 }) == nil, "unavailable input never displays")
    check(p.scrollLayoutDelay() == nil && f.scrollReads == n, "secure or untrusted state stops wheel checks")
    check(p.scrollObservationTarget(previous: editor) == nil, "stop observing on permission loss")
}

for blank in [false, true] {
    test("incomplete marker data cannot revive a hidden \(blank ? "line" : "glyph")") { f, p in
        let caret = f.setOverflow(isBlank: blank)
        f.hitElement = paragraph
        _ = p.read(1)
        _ = p.read(1.1)
        f.hitElement = overlay
        _ = p.read(1.2)
        check(p.read(1.24) == nil, "establish hidden marker")
        f.revision &+= 1
        let size = f.attrs[paragraph]![kAXSizeAttribute]
        f.attrs[paragraph]![kAXSizeAttribute] = nil
        p.feed(caret, 1.25)
        check(p.read(1.26) == nil, "no old geometry through transient missing marker frame")
        check(p.scrollLayoutDelay() == nil, "a consumed wheel tick cannot accelerate unrelated layout changes")
        f.attrs[paragraph]![kAXSizeAttribute] = size
        check(p.read(1.3) == nil, "evidence survives temporary failure")
        f.hitElement = paragraph
        check(p.read(1.34) == caret, "positive hit restores the marker")
    }
}

for textField in [false, true] {
    test(textField ? "multiline title with a marker" : "rich text heading with an editable ancestor") { f, p in
        let caret = f.setOverflow(isBlank: false)
        if textField {
            f.attrs[editor]![kAXRoleAttribute] = kAXTextFieldRole as NSString
        } else {
            f.attrs[app]![kAXFocusedUIElementAttribute] = second
            f.attrs[second]![kAXRoleAttribute] = "AXHeading" as NSString
            f.attrs[second]!["AXEditableAncestor"] = editor
        }
        f.hitElement = paragraph
        check(p.read(1) == caret && p.read(1.05) == caret, "marker visible")
        f.revision += 1
        f.hitElement = overlay
        check(p.read(1.1) == caret && p.read(1.15) == nil, "hide a stale marker after scrolling")
        f.hitElement = paragraph
        check(p.read(1.2) == caret, "return to the same line")
        f.set(0, count: 55, length: 55)
        p.feed(caret, 1.25)
        check(p.read(1.26) == nil, "selection still hides even with supplemental geometry")
    }
}

test("helper sample expires while AX is still answering") { f, p in
    let box = rect(223, 154, 20)
    p.feed(box, 1.1)
    check(p.read(1.12) == box, "fresh in the current session")
    var now = 1.95
    f.afterMissingBounds = { now += 0.22 }
    check(p.resolve(app: app, available: true, clock: { now }) == nil,
          "sample older than one second at the end of the request must not be drawn")
}

// Vary the distance to the next idle refresh by 1 ms across the full 250 ms
// interval. The first hit after either scroll is deliberately one frame old.
// This models scheduler delays only, not IPC or compositor wall time.
test("one stale hit across all scroll phases") { _, _ in
    for layoutEvent in [false, true] {
        var hidden = [Int](), restored = [Int]()
        for phase in 1...250 {
            let f = Fixture(), p = CaretResolver(ax: f, now: 0)
            _ = f.setOverflow(isBlank: false)
            f.hitElement = paragraph
            _ = p.read(0.25)
            _ = p.read(0.50)
            func delay(out: Bool) -> Int {
                f.revision += 1
                var ms = phase
                if layoutEvent, let wake = p.scrollLayoutDelay() {
                    ms = min(ms, Int((wake * 1_000).rounded()))
                }
                for probe in 0..<4 {
                    if probe > 0 { f.hitElement = out ? overlay : paragraph }
                    let result = p.read((out ? 1 : 2) + Double(ms) / 1_000)
                    if (result == nil) == out { return ms }
                    ms += Int((p.nextInterval(moving: false) * 1_000).rounded())
                }
                fatalError("no response to wheel activity")
            }
            hidden.append(delay(out: true))
            restored.append(delay(out: false))
        }
        check(hidden.max()! <= (layoutEvent ? 80 : 314), "bounded scroll-out delay")
        check(restored.max()! <= (layoutEvent ? 48 : 282), "bounded scroll-in delay")
        print("Simulated max ms (layout event \(layoutEvent)): hide \(hidden.max()!), return \(restored.max()!)")
    }
}

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let resources = root.appendingPathComponent("Contents/Resources")
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
check(CaretResolver.accessibilityAttributes(bundleURL: root, identifier: "org.example") == [], "unrelated native app")
check(CaretResolver.accessibilityAttributes(bundleURL: root, identifier: "com.google.Chrome.beta") == ["AXEnhancedUserInterface"], "Chrome")
try Data().write(to: resources.appendingPathComponent("app.asar"))
check(CaretResolver.accessibilityAttributes(bundleURL: root, identifier: "com.openai.codex") ==
      ["AXManualAccessibility", "AXEnhancedUserInterface"], "renamed Electron package")
print("PASS accessibility activation and \(passed) total checks")
