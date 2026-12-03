import SailDesign
import SailTouch
import Testing
import UIKit

/// The touch kit's values on the simulator: tokens become colours in both looks, styles become
/// fonts that follow the text size, and what a finger taps is at least a finger tall.
@MainActor
@Suite struct TouchTests {
    static let fonts = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "SailApp/Fonts")

    static func rgba(_ colour: UIColor, _ style: UIUserInterfaceStyle) -> [Double] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        colour.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue, alpha].map { (Double($0) * 255).rounded() }
    }

    @Test func aTokenIsItsLooksColourInLightAndInDark() {
        let text = UIColor.ink { $0.text }, surface = UIColor.ground { $0.surface }
        #expect(Self.rgba(text, .light) == [0x0E, 0x12, 0x17, 255])
        #expect(Self.rgba(text, .dark) == [0xF6, 0xF1, 0xE9, 255])
        #expect(Self.rgba(surface, .light) == [0xFD, 0xFF, 0xFF, 255])
        #expect(Self.rgba(surface, .dark) == [0x12, 0x17, 0x1B, 255])
        #expect(Self.rgba(.ink(orNone: { _ in nil }), .light)[3] == 0)
    }

    @Test func increaseContrastTakesTheStrongerLook() {
        let traits = UITraitCollection { $0.userInterfaceStyle = .dark; $0.accessibilityContrast = .high }
        #expect(traits.look == Look.dark.contrasted())
        #expect(UITraitCollection(userInterfaceStyle: .light).look == Look.light)
    }

    @Test func aStyleIsItsOwnSizeAtTheDefaultTextSizeInItsOwnFace() throws {
        let type = try TouchType(directory: Self.fonts)
        let standard = UITraitCollection(preferredContentSizeCategory: .large)
        #expect(abs(UIFontMetrics.default.scaledValue(for: TextStyle.body.size, compatibleWith: standard) - TextStyle.body.size) < 0.01)
        #expect(type.font(.pageTitle).familyName == TitleFont.family)
        #expect(type.font(.eyebrow).fontName == LabelFont.face(.medium))
        #expect(abs(type.font(.labelStrong).pointSize - TextStyle.labelStrong.size) < 0.01)
        #expect(type.font(.labelStrong).fontDescriptor != type.font(.label).fontDescriptor)
    }

    @Test func everyFaceKeepsItsFaceAtTheLargestTextSize() throws {
        let type = try TouchType(directory: Self.fonts)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        #expect(type.font(.pageTitle, in: largest).familyName == TitleFont.family)
        #expect(type.font(.pageTitle, in: largest).pointSize > 2 * TextStyle.pageTitle.size)
        #expect(type.font(.eyebrow, in: largest).fontName == LabelFont.face(.medium))
        #expect(type.font(.code, in: largest).fontName == LabelFont.face(.regular))
        #expect(type.font(.code, in: largest).pointSize > 2 * TextStyle.code.size)
    }

    @Test func aBarsTitleGrowsGentlyAndFitsTheNarrowestPhoneAtTheLargestTextSize() throws {
        let type = try TouchType(directory: Self.fonts)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let title = type.font(.pageTitle, scaledAs: .largeTitle, in: largest)
        #expect(title.familyName == TitleFont.family)
        #expect(title.pointSize > TextStyle.pageTitle.size)
        #expect(title.pointSize < 2 * TextStyle.pageTitle.size)
        #expect(("Workspaces" as NSString).size(withAttributes: [.font: title]).width < 320 - 2 * Look.Space.l)
        #expect(abs(type.font(.pageTitle, scaledAs: .largeTitle, in: UITraitCollection(preferredContentSizeCategory: .large)).pointSize - TextStyle.pageTitle.size) < 0.01)
    }

    @Test func theAvatarIsItsDiscUnderAFingersTargetAndNoGlassIsLaidUnderIt() throws {
        var taps = 0
        let avatar = Avatar("U", type: try TouchType(directory: Self.fonts)) { taps += 1 }
        #expect(avatar.initial == "U")
        #expect(avatar.drawn.size == CGSize(width: Look.avatarSide, height: Look.avatarSide))
        let fitted = avatar.systemLayoutSizeFitting(.zero)
        #expect(fitted.width >= Look.touchTarget)
        #expect(fitted.height >= Look.touchTarget)
        avatar.sendActions(for: .touchUpInside)
        #expect(taps == 1)
        let item = TouchBar.item(avatar)
        #expect(item.customView === avatar)
        #expect(item.hidesSharedBackground)
    }

    @Test func aListKeepsAReadableWidthCentredOnAWideScreen() throws {
        let list = TouchList(type: try TouchType(directory: Self.fonts))
        list.show([TouchList.Group(head: "harbor", rows: [TouchRow(TouchRow.Content(name: "dock"), type: try TouchType(directory: Self.fonts))])])
        let screen = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        screen.addSubview(list)
        list.fill(screen)
        screen.layoutIfNeeded()
        let column = try #require(list.subviews.first { $0 is UIStackView })
        #expect(abs(column.frame.width - Look.readableWidth) < 0.01)
        #expect(abs(column.frame.midX - 512) < 0.01)
        screen.frame.size.width = 390
        screen.layoutIfNeeded()
        #expect(abs(column.frame.width - 390) < 0.01)
    }

    @Test func textFollowsThePersonsTextSize() throws {
        let type = try TouchType(directory: Self.fonts)
        let label = type.words("dock", .body) { $0.text }
        #expect(label.adjustsFontForContentSizeCategory)
        #expect(label.numberOfLines == 0)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        #expect(UIFontMetrics.default.scaledValue(for: TextStyle.body.size, compatibleWith: largest) > 2 * TextStyle.body.size)
    }

    @Test func whatAFingerTapsIsAFingerTall() throws {
        let type = try TouchType(directory: Self.fonts)
        let button = TouchButton("Continue", .primary, type: type), row = TouchRow(TouchRow.Content(name: "dock"), type: type) {}
        let field = TouchField(label: "Control plane", placeholder: "", secure: false, type: type)
        for view in [button, row, field] as [UIView] {
            #expect(view.systemLayoutSizeFitting(CGSize(width: 320, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height >= Look.touchTarget)
        }
        let link = TouchLink("Change", type: type) {}
        link.frame = CGRect(x: 0, y: 0, width: 60, height: 16)
        #expect(link.point(inside: CGPoint(x: 30, y: -10), with: nil))
        #expect(!link.point(inside: CGPoint(x: 30, y: -20), with: nil))
    }

    @Test func aButtonSaysWhatItIsDoingAndTakesNoTapWhileBusy() throws {
        let button = TouchButton("Continue", .primary, type: try TouchType(directory: Self.fonts))
        button.frame = CGRect(x: 0, y: 0, width: 200, height: 44)
        #expect(button.doing == ButtonState())
        #expect(button.point(inside: CGPoint(x: 10, y: 10), with: nil))
        button.busy = true
        button.isHighlighted = true
        #expect(button.doing == ButtonState(pressed: true, busy: true))
        #expect(!button.point(inside: CGPoint(x: 10, y: 10), with: nil))
        button.isEnabled = false
        #expect(abs(button.alpha - Look.dim) < 0.001)
    }

    @Test func aFieldShowsItsRefusalInPlaceOfItsHelp() throws {
        let field = TouchField(label: "Control plane", placeholder: "", secure: true, type: try TouchType(directory: Self.fonts))
        field.help = "The address your admin gave you."
        #expect(field.doing == FieldState())
        #expect(field.input.isSecureTextEntry)
        field.refusal = ["Can’t reach it.", "Try again."]
        #expect(field.doing.failed)
        field.isEnabled = false
        #expect(!field.input.isEnabled)
    }

    @Test func aRowWithNowhereToGoTakesNoTapAndOneWithSomewhereDoes() throws {
        let type = try TouchType(directory: Self.fonts)
        var taps = 0
        let row = TouchRow(TouchRow.Content(name: "dock"), type: type) { taps += 1 }
        #expect(row.isEnabled)
        #expect(!TouchRow(TouchRow.Content(name: "Other people's · 2"), type: type).isEnabled)
        let list = TouchList(type: type)
        list.show([TouchList.Group(head: "harbor", rows: [row], words: ["No sessions"])])
        #expect(list.groups.first?.rows.count == 1)
        #expect(taps == 0)
    }
}
