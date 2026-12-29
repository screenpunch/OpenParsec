import SwiftUI

// The violet from the app icon in two strengths, both in the asset catalog with an
// increased-contrast version. AccentFill carries white text. AccentColor is lighter and stays
// readable as text on black.
extension Color {
	static let accentFill = Color("AccentFill")
	// The two ends of the app icon's background.
	static let iconIndigo = Color(red: 0.13, green: 0, blue: 0.52)
	static let iconPurple = Color(red: 0.36, green: 0, blue: 0.54)

	// The raised pair of grays iOS uses in dark sheets, for settings shown over the stream. The
	// normal black background would run into the black bars around the picture.
	static let raisedBackground = raised(.systemGroupedBackground)
	static let raisedRow = raised(.secondarySystemGroupedBackground)

	private static func raised(_ color: UIColor) -> Color {
		Color(uiColor: color.resolvedColor(with: UITraitCollection { traits in
			traits.userInterfaceStyle = .dark
			traits.userInterfaceLevel = .elevated
		}))
	}
}

// Slides or fades out without catching taps meant for what is underneath.
private struct PassthroughRemoval: ViewModifier {
	let shown: Bool
	var offset: CGFloat = 0

	func body(content: Content) -> some View {
		content
			.opacity(shown ? 1 : 0)
			.offset(x: shown || UIAccessibility.isReduceMotionEnabled ? 0 : offset)
			.allowsHitTesting(shown)
	}
}

extension AnyTransition {
	static func passthroughRemoval(offset: CGFloat = 0) -> AnyTransition {
		.modifier(active: PassthroughRemoval(shown: false, offset: offset), identity: PassthroughRemoval(shown: true))
	}
}

// Side by side, or stacked when the text is too large for that.
struct AdaptiveStack<Content: View>: View {
	let stacked: Bool
	var alignment = VerticalAlignment.center
	let spacing: CGFloat
	let stackedSpacing: CGFloat
	@ViewBuilder let content: Content

	var body: some View {
		if stacked {
			VStack(alignment: .leading, spacing: stackedSpacing) { content }
		} else {
			HStack(alignment: alignment, spacing: spacing) { content }
		}
	}
}

// NavigationStack, back to iOS 15.
struct Navigation<Content: View>: View {
	@ViewBuilder let content: Content

	var body: some View {
		if #available(iOS 16, *) {
			NavigationStack { content }
		} else {
			NavigationView { content }.navigationViewStyle(.stack)
		}
	}
}

// The logo from the app icon. The artwork has wide empty margins, so this sizes the visible part.
struct LogoMark: View {
	let height: CGFloat

	var body: some View {
		Image("IconTransparent")
			.resizable()
			.frame(width: height * 1.5, height: height * 1.5)
			.frame(width: height * 0.66, height: height)
			.accessibilityHidden(true)
	}
}

// The app's name in the lettering of the launch screen.
struct Wordmark: View {
	let height: CGFloat

	var body: some View {
		Image("LogoShadow")
			.resizable()
			.frame(width: height * 1588 / 238, height: height)
			.accessibilityLabel(Text(verbatim: "OpenParsec"))
	}
}

// Lets the glass shapes inside turn into each other.
struct GlassGroup<Content: View>: View {
	@ViewBuilder let content: Content

	var body: some View {
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			GlassEffectContainer { content }
		} else {
			content
		}
		#else
		content
		#endif
	}
}

extension View {
	@ViewBuilder
	func bouncesOnlyWhenScrollable() -> some View {
		if #available(iOS 16.4, *) { scrollBounceBehavior(.basedOnSize) } else { self }
	}

	@ViewBuilder
	func dismissesKeyboardOnScroll() -> some View {
		if #available(iOS 16, *) { scrollDismissesKeyboard(.interactively) } else { self }
	}

	@ViewBuilder
	func startsAtBottom() -> some View {
		if #available(iOS 17, *) { defaultScrollAnchor(.bottom) } else { self }
	}

	@ViewBuilder
	func replacesSymbolSmoothly() -> some View {
		if #available(iOS 17, *) { contentTransition(.symbolEffect(.replace)) } else { self }
	}

	func onHeightChange(_ action: @escaping (CGFloat) -> Void) -> some View {
		background(GeometryReader { proxy in
			Color.clear
				.onAppear { action(proxy.size.height) }
				.onChange(of: proxy.size.height, perform: action)
		})
	}

	// An iPad window has its close and resize controls over the top left corner. Toolbars make room for them, other
	// views have to ask. This changes nothing in full screen or on an iPhone.
	@ViewBuilder
	func clearOfWindowControls(_ edge: Edge.Set, sizeToFit: Bool = false) -> some View {
		#if compiler(>=6.2)
		if #available(iOS 26, *) { containerCornerOffset(edge, sizeToFit: sizeToFit) } else { self }
		#else
		self
		#endif
	}

	// Toolbar content can't contain an `if` before iOS 16, so these choose between whole toolbars.

	// Closes a sheet whose changes apply right away, so there is nothing to confirm.
	@ViewBuilder
	func closeButton(_ close: @escaping () -> Void) -> some View {
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close, action: close) } }
		} else {
			toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) } }
		}
		#else
		toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) } }
		#endif
	}

	// The logo in the leading corner, without the glass that buttons get.
	@ViewBuilder
	func logoToolbar(showsName: Bool) -> some View {
		let logo = HStack(spacing: 10) {
			LogoMark(height: 28)
			if showsName { Wordmark(height: 17) }
		}
		// The bar centers anything narrower than a button, which would miss the title's margin.
		.frame(minWidth: 44, alignment: .leading)
		.padding(.leading, UIDevice.current.userInterfaceIdiom == .pad ? 10 : 0)
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			toolbar { ToolbarItem(placement: .topBarLeading) { logo }.sharedBackgroundVisibility(.hidden) }
		} else {
			toolbar { ToolbarItem(placement: .topBarLeading) { logo } }
		}
		#else
		toolbar { ToolbarItem(placement: .topBarLeading) { logo } }
		#endif
	}

	// Two sets of buttons at the trailing edge, each on its own glass.
	@ViewBuilder
	func trailingToolbar<First: View, Second: View>(@ViewBuilder first: () -> First, @ViewBuilder second: () -> Second) -> some View {
		let first = ToolbarItemGroup(placement: .topBarTrailing, content: first)
		let second = ToolbarItemGroup(placement: .topBarTrailing, content: second)
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			toolbar {
				first
				ToolbarSpacer(.fixed, placement: .topBarTrailing)
				second
			}
		} else {
			toolbar { first; second }
		}
		#else
		toolbar { first; second }
		#endif
	}

	// The main action on a screen. Its label should fill the width.
	func primaryActionStyle(tint: Color = .accentFill) -> some View {
		buttonStyle(.borderedProminent)
			.buttonBorderShape(.capsule)
			.controlSize(.large)
			.tint(tint)
	}

	// Buttons floating over a dimmed screen.
	@ViewBuilder
	func floatingButtonStyle() -> some View {
		#if compiler(>=6.2)
		if #available(iOS 26, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
		#else
		buttonStyle(.bordered)
		#endif
	}

	// Controls floating over the stream. Shapes with the same id morph into each other. The tint is
	// the 35% dimming Apple recommends over bright content: a white remote desktop would otherwise
	// leave the smaller text too faint. Fading is a clearer glass, because glass at less than full
	// opacity gets no touches.
	@ViewBuilder
	func glassControls(cornerRadius: CGFloat, id: String, in namespace: Namespace.ID, interactive: Bool = false, faded: Bool = false) -> some View {
		let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			glassEffect((faded ? Glass.clear : .regular).tint(.black.opacity(faded ? 0.3 : 0.35)).interactive(interactive), in: shape)
				.glassEffectID(id, in: namespace)
		} else {
			background(faded ? .ultraThinMaterial : .regularMaterial, in: shape)
		}
		#else
		background(faded ? .ultraThinMaterial : .regularMaterial, in: shape)
		#endif
	}

	// Follows the rounding of the display where the system can tell.
	@ViewBuilder
	func clipConcentric(minimum: CGFloat) -> some View {
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			clipShape(.rect(corners: .concentric(minimum: .fixed(minimum)), isUniform: true))
		} else {
			clipShape(.rect(cornerRadius: minimum, style: .continuous))
		}
		#else
		clipShape(.rect(cornerRadius: minimum, style: .continuous))
		#endif
	}
}
