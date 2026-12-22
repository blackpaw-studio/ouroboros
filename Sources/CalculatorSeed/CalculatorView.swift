// SPDX-License-Identifier: Apache-2.0
import SwiftUI

// The calculator screen: tape, display, keypad. Keys come from Keys.swift; this file only draws them.
// The top-right corner (44 pt) belongs to the host, so nothing is drawn there.
//
// One colour rule: everything the calculator started with is green, and everything it has grown is yellow.

private enum Metrics {
    static let gap: CGFloat = 7
    static let margin: CGFloat = 14
    static let corner: CGFloat = 13
    /// How far a key stands above its base. Pressing a key pushes it down by this much.
    static let lip: CGFloat = 3
    /// The host's ring plus some air. The tape keeps this much clear on its right and is never shorter than it.
    static let hostCorner: CGFloat = 44 + 8

    /// Key height depends on the screen only, never on how many keys there are, so adding a key moves nothing.
    /// Runs from 50 pt on an iPhone SE to 74 pt on a Pro Max.
    static func keyHeight(screen: CGFloat) -> CGFloat { min(max(screen * 0.115 - 24, 50), 74) }
    static func grownKeyHeight(screen: CGFloat) -> CGFloat { max(keyHeight(screen: screen) * 0.82, 44) }
}

private enum Palette {
    static let ground = Color(light: 0xDCE5DE, dark: 0x0D1512)
    static let ink = Color(light: 0x12251D, dark: 0xE9F2EC)
    static let quietInk = Color(light: 0x4C6358, dark: 0x8FA79B)
    static let digit = Color(light: 0xF8FBF8, dark: 0x23312B)
    static let function = Color(light: 0xBFD0C5, dark: 0x35483F)
    static let equals = Color(light: 0x17573F, dark: 0x86D9B4)
    static let equalsInk = Color(light: 0xFFFFFF, dark: 0x0B241A)
    static let operationInk = Color(light: 0x0F4A34, dark: 0x9BE5C4)
    static let grown = Color(light: 0xF3E2A6, dark: 0x4A3C10)
    static let grownInk = Color(light: 0x423200, dark: 0xFFDE85)
    static let newest = Color(light: 0xFFC629, dark: 0xFFC629)
    static let newestInk = Color(light: 0x2B2000, dark: 0x2B2000)
    static let blank = Color(light: 0x8A6500, dark: 0xD9A92A)
}

private extension Color {
    init(light: UInt32, dark: UInt32) {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        self.init(UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }
}

struct CalculatorView: View {
    @ObservedObject var model: CalculatorModel

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: Metrics.gap) {
                // When space runs short the tape gives way first, then the display, then the added keys scroll.
                TapeView(tape: model.calculator.tape)
                DisplayView(calculator: model.calculator, size: geo.size.height * 0.11)
                    .layoutPriority(1)
                KeypadView(rows: Keypad.rows, extras: Keypad.extras, screen: geo.size, press: model.press)
                    .layoutPriority(2)
            }
            .padding(.horizontal, Metrics.margin)
            .padding(.bottom, Metrics.gap)
        }
        .fontWidth(.condensed)   // long numbers and long key labels both fit at a readable size
        .foregroundStyle(Palette.ink)
        .background(Palette.ground.ignoresSafeArea())
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

// MARK: Tape

/// Past sums run down the left like a paper roll, which leaves the right side to the display and the host's ring.
private struct TapeView: View {
    let tape: [TapeEntry]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                // Not lazy: estimated row heights make the tape open short of its last line.
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(tape.enumerated()), id: \.offset) { _, entry in
                        (Text(entry.expression + " = ").foregroundStyle(Palette.quietInk)
                            + Text(Calculator.grouped(entry.result)).fontWeight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.6).truncationMode(.head)
                    }
                }
                .id("tape")
                .font(.callout.monospacedDigit())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.bottom)
            .onChange(of: tape.count) { _, _ in withAnimation { proxy.scrollTo("tape", anchor: .bottom) } }
            .mask(LinearGradient(colors: [.clear, .black, .black], startPoint: .top, endPoint: .init(x: 0.5, y: 0.2)))
            .accessibilityLabel("Tape")
        }
        .padding(.trailing, Metrics.hostCorner)
        .frame(minHeight: Metrics.hostCorner, maxHeight: .infinity)
    }
}

// MARK: Display

private struct DisplayView: View {
    let calculator: Calculator
    let size: CGFloat

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(calculator.pendingText.isEmpty ? " " : calculator.pendingText)
                .font(.title3.monospacedDigit()).foregroundStyle(Palette.quietInk)
                .fixedSize(horizontal: false, vertical: true)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)   // the number below matters more
            Text(calculator.displayText)
                .font(.system(size: size, weight: .medium).monospacedDigit())
                .contentTransition(.identity)
        }
        .lineLimit(1).minimumScaleFactor(0.3)
        .frame(maxWidth: .infinity, minHeight: size, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Display")
        .accessibilityValue(calculator.displayText)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

// MARK: Keypad

/// The main pad stays put at the bottom. Added keys stack up above it and take their space from the tape.
private struct KeypadView: View {
    let rows: [[Key]]
    let extras: [Key]
    let screen: CGSize
    let press: (Key) -> Void

    var body: some View {
        VStack(spacing: Metrics.gap) {
            // Scrolls only once the tape has no more room to give. The blank and newest keys are at the top, in view.
            ScrollView(showsIndicators: false) {
                grid(Keypad.grownRows(extras), height: grownHeight)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minHeight: grownHeight, maxHeight: grownTotal)
            grid(rows, height: Metrics.keyHeight(screen: screen.height))
        }
    }

    private var grownHeight: CGFloat { Metrics.grownKeyHeight(screen: screen.height) }
    private var grownTotal: CGFloat {
        let count = CGFloat(Keypad.grownRows(extras).count)
        return count * grownHeight + (count - 1) * Metrics.gap
    }

    private func grid(_ rows: [[Key]], height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Metrics.gap) {
                    ForEach(row) { key in
                        KeyButton(key: key, isNewest: key.look == .added && key.id == extras.last?.id, press: press)
                            .frame(width: width(of: key), height: height)
                    }
                }
            }
        }
    }

    private func width(of key: Key) -> CGFloat {
        let columns = CGFloat(Keypad.columns), span = CGFloat(key.columns)
        let column = (screen.width - 2 * Metrics.margin - (columns - 1) * Metrics.gap) / columns
        return max(column * span + Metrics.gap * (span - 1), 0)
    }
}

// MARK: Key

private struct KeyButton: View {
    let key: Key
    let isNewest: Bool
    let press: (Key) -> Void
    @ScaledMetric(relativeTo: .title) private var symbolSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var wordSize: CGFloat = 20

    private var font: Font {
        if key.look == .operation || key.look == .equals {
            return .system(size: min(symbolSize * 1.2, 46), weight: .semibold).width(.standard)
        }
        let isSymbol = key.label.count <= 2
        return .system(size: isSymbol ? min(symbolSize, 42) : min(wordSize, 28), weight: .medium)
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if key.look == .edit { Ouroboros.requestEdit() } else { press(key) }
        } label: {
            Text(key.label)
                .font(font)
                .multilineTextAlignment(.center)
                .lineLimit(key.label.contains(" ") ? 2 : 1).minimumScaleFactor(0.5)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(KeyStyle(look: key.look, isNewest: isNewest))
        .accessibilityLabel(key.accessibilityLabel)
        .accessibilityHint(key.look == .edit ? "Describe a change and the calculator rewrites itself" : "")
    }
}

private struct KeyStyle: ButtonStyle {
    let look: KeyLook
    let isNewest: Bool

    private var colors: (face: Color, ink: Color) {
        if isNewest { return (Palette.newest, Palette.newestInk) }
        switch look {
        case .digit: return (Palette.digit, Palette.ink)
        case .function: return (Palette.function, Palette.ink)
        case .operation: return (Palette.function, Palette.operationInk)
        case .equals: return (Palette.equals, Palette.equalsInk)
        case .added: return (Palette.grown, Palette.grownInk)
        case .edit: return (.clear, Palette.blank)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
        let isPressed = configuration.isPressed
        Group {
            if look == .edit {
                configuration.label
                    .background(Palette.newest.opacity(isPressed ? 0.5 : 0.12), in: shape)
                    .overlay(shape.strokeBorder(Palette.blank, style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
            } else {
                configuration.label
                    .background(colors.face, in: shape)
                    .padding(.bottom, Metrics.lip)
                    .offset(y: isPressed ? Metrics.lip : 0)
                    .background {
                        shape.fill(colors.face).overlay(shape.fill(.black.opacity(0.28))).padding(.top, Metrics.lip)
                    }
            }
        }
        .foregroundStyle(colors.ink)
        .contentShape(shape)
        .animation(.easeOut(duration: 0.1), value: isPressed)
    }
}
