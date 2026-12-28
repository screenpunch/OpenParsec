import SwiftUI

// The violet from the app icon in two strengths, both in the asset catalog with an
// increased-contrast version. AccentFill carries white text. AccentColor is lighter and stays
// readable as text on black.
extension Color {
	static let accentFill = Color("AccentFill")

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
struct PassthroughRemoval: Transition {
	var offset: CGFloat = 0

	func body(content: Content, phase: TransitionPhase) -> some View {
		content
			.opacity(phase.isIdentity ? 1 : 0)
			.offset(x: phase.isIdentity || UIAccessibility.isReduceMotionEnabled ? 0 : offset)
			.allowsHitTesting(phase.isIdentity)
	}
}

// Closes a sheet whose changes apply right away, so there is nothing to confirm.
struct CloseToolbarItem: ToolbarContent {
	let close: () -> Void

	var body: some ToolbarContent {
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			ToolbarItem(placement: .cancellationAction) { Button(role: .close, action: close) }
		} else {
			ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
		}
		#else
		ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
		#endif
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
	// The main action on a screen. Its label should fill the width.
	func primaryActionStyle() -> some View {
		buttonStyle(.borderedProminent)
			.buttonBorderShape(.capsule)
			.controlSize(.large)
			.tint(.accentFill)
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
	// leave the smaller text too faint.
	@ViewBuilder
	func glassControls(cornerRadius: CGFloat, id: String, in namespace: Namespace.ID, interactive: Bool = false) -> some View {
		let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
		#if compiler(>=6.2)
		if #available(iOS 26, *) {
			glassEffect(.regular.tint(.black.opacity(0.35)).interactive(interactive), in: shape)
				.glassEffectID(id, in: namespace)
		} else {
			background(.regularMaterial, in: shape)
		}
		#else
		background(.regularMaterial, in: shape)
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
