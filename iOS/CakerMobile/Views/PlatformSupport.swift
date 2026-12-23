//
//  PlatformSupport.swift
//  CakerMobile
//
//  What iPhone and iPad have and Apple TV doesn't, so that the views stay shared.
//
import SwiftUI

extension View {
	/// The inline navigation title of iOS; tvOS has a single title style.
	@ViewBuilder
	func inlineNavigationTitle() -> some View {
		#if os(tvOS)
		self
		#else
		navigationBarTitleDisplayMode(.inline)
		#endif
	}

	/// The swipe actions of a row. tvOS has none: a row that has them also offers them in its context menu (hold the click).
	@ViewBuilder
	func rowSwipeActions<Actions: View>(edge: HorizontalEdge = .trailing, @ViewBuilder content: () -> Actions) -> some View {
		#if os(tvOS)
		self
		#else
		swipeActions(edge: edge, content: content)
		#endif
	}

	@ViewBuilder
	func selectableText() -> some View {
		#if os(tvOS)
		self
		#else
		textSelection(.enabled)
		#endif
	}

	/// A search field over a list. On Apple TV it would take the whole screen for lists this short, so there is none.
	@ViewBuilder
	func listSearch(text: Binding<String>, prompt: LocalizedStringKey) -> some View {
		#if os(tvOS)
		self
		#else
		searchable(text: text, prompt: prompt)
		#endif
	}

	/// A list row that selects `tag`. On iOS that is the list's selection. Apple TV has no split view to show the selection
	/// in, so the row is a button (`RootView` pushes what it selects).
	@ViewBuilder
	func listRow<Tag: Hashable>(selecting tag: Tag, in selection: Binding<Tag?>) -> some View {
		#if os(tvOS)
		Button {
			selection.wrappedValue = tag
		} label: {
			self
		}
		#else
		self.tag(tag)
		#endif
	}

	/// A sheet. On Apple TV a sheet is a small box that no form fits in, so it takes the whole screen.
	@ViewBuilder
	func formSheet<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
		#if os(tvOS)
		fullScreenCover(isPresented: isPresented) {
			content()
				.background(.thickMaterial)
		}
		#else
		sheet(isPresented: isPresented, content: content)
		#endif
	}

	@ViewBuilder
	func formSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
		#if os(tvOS)
		fullScreenCover(item: item, onDismiss: onDismiss) { item in
			content(item)
				.background(.thickMaterial)
		}
		#else
		sheet(item: item, onDismiss: onDismiss, content: content)
		#endif
	}

	/// A row that only shows something. Apple TV scrolls by moving the focus, so it has to be able to take it: without
	/// that, the rows below a screenful of information can't be reached. `action` is what a click on the row does there; iOS
	/// ignores it, the row having its own buttons.
	@ViewBuilder
	func readableRow(action: @escaping () -> Void = {}) -> some View {
		#if os(tvOS)
		Button(action: action) {
			self
		}
		#else
		self
		#endif
	}

	/// For buttons sharing one row: they need a visible focus on Apple TV, and must not merge into one tap target on iOS.
	@ViewBuilder
	func rowButtonStyle() -> some View {
		#if os(tvOS)
		buttonStyle(.bordered)
		#else
		buttonStyle(.borderless)
		#endif
	}

	/// The background of a bar pinned over a list.
	@ViewBuilder
	func pinnedBarBackground() -> some View {
		#if os(tvOS)
		self
		#else
		background(.bar)
		#endif
	}
}

extension View {
	/// A colored capsule behind a short status. The focused row of Apple TV is white, where a tint of the color can't be
	/// read: there the capsule is solid.
	func statusPill(_ color: Color) -> some View {
		modifier(StatusPill(color: color))
	}
}

private struct StatusPill: ViewModifier {
	let color: Color

	#if os(tvOS)
	@Environment(\.isFocused) private var isFocused
	#else
	private let isFocused = false
	#endif

	func body(content: Content) -> some View {
		content
			.foregroundStyle(isFocused ? Color.black : color)
			.background(color.opacity(isFocused ? 1 : 0.18), in: Capsule())
	}
}

extension View {
	/// Room between the icon and the title of the labels, which Apple TV draws touching each other. Set on each list and
	/// form rather than on the whole app, where it would also give titles to the icons of the navigation bar.
	@ViewBuilder
	func spacedLabels() -> some View {
		#if os(tvOS)
		labelStyle(SpacedLabelStyle())
		#else
		self
		#endif
	}
}

#if os(tvOS)
private struct SpacedLabelStyle: LabelStyle {
	func makeBody(configuration: Configuration) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 20) {
			configuration.icon
				.frame(minWidth: 48) // so that the titles of consecutive rows line up
			configuration.title
		}
	}
}
#endif

/// A `Stepper`, which tvOS doesn't have: there it is a pair of buttons.
struct ValueStepper<Value: FixedWidthInteger & Strideable, Label: View>: View where Value.Stride: SignedInteger {
	@Binding var value: Value
	let range: ClosedRange<Value>
	var step: Value.Stride = 1
	@ViewBuilder let label: () -> Label

	var body: some View {
		#if os(tvOS)
		HStack {
			label()

			Button {
				value = value.advanced(by: -min(step, range.lowerBound.distance(to: value)))
			} label: {
				Image(systemName: "minus")
			}
			.disabled(value <= range.lowerBound)
			.accessibilityLabel("Decrease")

			Button {
				value = value.advanced(by: min(step, value.distance(to: range.upperBound)))
			} label: {
				Image(systemName: "plus")
			}
			.disabled(value >= range.upperBound)
			.accessibilityLabel("Increase")
		}
		.buttonStyle(.bordered)
		#else
		Stepper(value: $value, in: range, step: step, label: label)
		#endif
	}
}

/// A share of something used: a gauge on iOS, a progress bar on Apple TV (which has no `Gauge`).
struct UsageGauge: View {
	let title: LocalizedStringKey
	/// 0...1
	let fraction: Double
	let value: String

	var body: some View {
		let fraction = min(max(self.fraction.isFinite ? self.fraction : 0, 0), 1)

		#if os(tvOS)
		VStack(alignment: .leading, spacing: 8) {
			HStack {
				Text(title)
				Spacer()
				Text(value)
					.foregroundStyle(.secondary)
			}

			ProgressView(value: fraction)
		}
		.focusable()
		#else
		Gauge(value: fraction) {
			Text(title)
		} currentValueLabel: {
			Text(value)
		}
		#endif
	}
}
