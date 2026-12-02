// Burning Monk house style: chunky, heavyweight, film-set paperwork.
// Black and bone, amber as the signal colour, red for damage and record,
// green only for clean. Solid fills, hard offset shadows, no hairlines.
import AppKit
import SwiftUI

enum BM {
    static let ink = Color(red: 0.055, green: 0.051, blue: 0.047)       // window
    static let panel = Color(red: 0.102, green: 0.094, blue: 0.086)     // cards
    static let raised = Color(red: 0.149, green: 0.137, blue: 0.125)    // fields, idle buttons
    static let bone = Color(red: 0.914, green: 0.886, blue: 0.827)
    static let boneDim = Color(red: 0.914, green: 0.886, blue: 0.827).opacity(0.62)
    static let amber = Color(red: 0.949, green: 0.639, blue: 0.227)
    static let red = Color(red: 0.898, green: 0.282, blue: 0.227)
    static let green = Color(red: 0.435, green: 0.749, blue: 0.451)
    static let shadow = Color.black

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .black, design: .default) }
    static func heavy(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .default) }
    static func body(_ size: CGFloat = 16) -> Font { .system(size: size, weight: .semibold, design: .default) }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// Tracked capitals for headings, labels and buttons.
struct Caps: View {
    let text: String
    var size: CGFloat = 14
    var color: Color = BM.boneDim
    var body: some View {
        Text(text.uppercased()).font(BM.heavy(size)).kerning(size * 0.12).foregroundColor(color)
    }
}

// A card: solid fill, 4 pt corners, hard offset shadow.
struct Card<Content: View>: View {
    var fill: Color = BM.panel
    let content: Content
    init(fill: Color = BM.panel, @ViewBuilder content: () -> Content) {
        self.fill = fill
        self.content = content()
    }
    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(fill))
            .background(RoundedRectangle(cornerRadius: 4).fill(BM.shadow).offset(x: 5, y: 5))
    }
}

enum ButtonKind { case primary, danger, plain, go }

struct ChunkyButtonStyle: ButtonStyle {
    var kind: ButtonKind = .plain
    var height: CGFloat = 46
    var wide = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color
        let text: Color
        switch kind {
        case .primary: fill = BM.amber; text = BM.ink
        case .danger: fill = BM.red; text = BM.ink
        case .go: fill = BM.green; text = BM.ink
        case .plain: fill = BM.raised; text = BM.bone
        }
        let pressed = configuration.isPressed
        return configuration.label
            .font(BM.heavy(15))
            .foregroundColor(text)
            .padding(.horizontal, 20)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: height)
            .background(RoundedRectangle(cornerRadius: 4).fill(fill))
            .background(RoundedRectangle(cornerRadius: 4).fill(BM.shadow).offset(x: pressed ? 1 : 4, y: pressed ? 1 : 4))
            .offset(x: pressed ? 3 : 0, y: pressed ? 3 : 0)
            .opacity(enabled ? 1 : 0.35)
            .contentShape(Rectangle())
    }
}

struct ChunkyButton: View {
    let title: String
    var kind: ButtonKind = .plain
    var wide = false
    var height: CGFloat = 46
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title.uppercased()).kerning(1.6).lineLimit(1)
        }
        .buttonStyle(ChunkyButtonStyle(kind: kind, height: height, wide: wide))
    }
}

// A stamped status label, like an ink stamp on a camera report.
struct Stamp: View {
    let text: String
    var color: Color = BM.amber
    var body: some View {
        Text(text.uppercased())
            .font(BM.mono(13, .heavy))
            .kerning(1.5)
            .foregroundColor(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(color, lineWidth: 2))
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var color: Color = BM.bone
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Caps(text: label, size: 12)
            Text(value).font(BM.mono(30, .heavy)).foregroundColor(color).lineLimit(1).minimumScaleFactor(0.5)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
    }
}

// Clapperboard stripes.
struct Stripes: View {
    var height: CGFloat = 12
    var body: some View {
        GeometryReader { geo in
            Path { p in
                let w = geo.size.width
                var x: CGFloat = -height
                while x < w + height {
                    p.move(to: CGPoint(x: x, y: height))
                    p.addLine(to: CGPoint(x: x + height, y: 0))
                    p.addLine(to: CGPoint(x: x + height * 2, y: 0))
                    p.addLine(to: CGPoint(x: x + height, y: height))
                    p.closeSubpath()
                    x += height * 2
                }
            }
            .fill(BM.bone)
        }
        .frame(height: height)
        .background(BM.ink)
        .clipped()
    }
}

// A big text field with a label above it.
struct BigField: View {
    let label: String
    @Binding var text: String
    var placeholder = ""
    var mono = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps(text: label, size: 12)
            TextField(placeholder, text: $text)
                .textFieldStyle(PlainTextFieldStyle())
                .font(mono ? BM.mono(20) : BM.heavy(20))
                .foregroundColor(BM.bone)
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
        }
    }
}

// A chunky on/off switch with a caption.
struct BigToggle: View {
    let label: String
    @Binding var isOn: Bool
    var body: some View {
        Button(action: { isOn.toggle() }) {
            HStack(spacing: 12) {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(isOn ? BM.amber : BM.raised).frame(width: 54, height: 30)
                    RoundedRectangle(cornerRadius: 3).fill(isOn ? BM.ink : BM.boneDim).frame(width: 22, height: 22)
                        .padding(4)
                }
                Text(label.uppercased()).font(BM.heavy(14)).kerning(1.4).foregroundColor(BM.bone)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// Minus / value / plus.
struct BigStepper: View {
    func stepButton(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(BM.display(24)).foregroundColor(BM.bone).frame(width: 46, height: 44)
        }
        .buttonStyle(ChunkyButtonStyle(kind: .plain, height: 44))
        .fixedSize()
    }

    let label: String
    @Binding var value: Int
    var range: ClosedRange<Int>
    var unit = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps(text: label, size: 12)
            HStack(spacing: 10) {
                stepButton("−") { if value > range.lowerBound { value -= 1 } }
                Text("\(value)\(unit)").font(BM.mono(22, .heavy)).foregroundColor(BM.bone).frame(minWidth: 56)
                stepButton("+") { if value < range.upperBound { value += 1 } }
            }
        }
    }
}

extension View {
    func bmWindowBackground() -> some View { background(BM.ink.edgesIgnoringSafeArea(.all)) }
}
