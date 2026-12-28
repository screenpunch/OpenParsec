import Foundation

/// Parsec sends the picture of the computer's pointer, but not what kind of pointer it is. The text
/// pointer is a thin upright stem with a wider foot at each end, on Windows and on a Mac.
enum TextPointer {
	/// `pixels` is RGBA, 4 bytes per pixel.
	static func matches(_ pixels: UnsafeRawBufferPointer, width: Int, height: Int) -> Bool {
		guard width > 0, height > 0, pixels.count >= width * height * 4 else { return false }
		var rows: [ClosedRange<Int>?] = []
		for y in 0..<height {
			let solid = (0..<width).filter { pixels[(y * width + $0) * 4 + 3] > 100 }
			rows.append(solid.first.map { $0...solid.last! })
		}
		guard let top = rows.firstIndex(where: { $0 != nil }), let bottom = rows.lastIndex(where: { $0 != nil }) else { return false }
		let shape = rows[top...bottom].compactMap { $0 }
		guard shape.count >= 10, shape.count == bottom - top + 1 else { return false }

		let left = shape.map(\.lowerBound).min()!, right = shape.map(\.upperBound).max()!
		let widths = shape.map(\.count)
		let full = right - left + 1
		let end = max(1, shape.count / 6)
		let middle = widths[end..<(widths.count - end)].sorted()
		let stem = middle[middle.count / 2]

		let isUpright = full * 4 <= shape.count * 3
		let isThin = stem * 5 <= full * 3 && stem < full - 1
		let isStraight = middle.filter { $0 <= stem + 1 }.count * 5 >= middle.count * 4
		// an arrow is also wide near its ends, but comes to a point
		let hasFeet = [widths.prefix(2).max()!, widths.suffix(2).max()!].allSatisfy { $0 > stem + 1 && $0 * 5 >= full * 3 }
		let centre = shape[shape.count / 2]
		let isCentred = abs((centre.lowerBound + centre.upperBound) - (left + right)) * 5 <= full * 2
		return isUpright && isThin && isStraight && hasFeet && isCentred
	}
}
