// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// The app's colors, type and shapes, in one place.
enum Theme {
    static let accent = Color(red: 0.36, green: 0.33, blue: 0.95)
    static let title = Color.primary
    static let background = Color(.systemGroupedBackground)
    static let card = Color(.secondarySystemGroupedBackground)
    static let titleFont = Font.system(.largeTitle, design: .rounded).weight(.bold)
    static let cornerRadius: CGFloat = 24
}
