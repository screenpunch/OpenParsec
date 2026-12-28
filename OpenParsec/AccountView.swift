import SwiftUI

struct AccountView: View {
	let user: IdentifiableUserInfo?
	let friends: [IdentifiableUserInfo]
	let logout: () -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var confirmLogout = false

	var body: some View {
		NavigationStack {
			List {
				if let user {
					Section {
						PersonRow(user: user, size: 52)
					}
				}
				if !friends.isEmpty {
					Section("Friends") {
						ForEach(friends) { PersonRow(user: $0, size: 36) }
					}
				}
				Section {
					Button("Log Out", role: .destructive) { confirmLogout = true }
						.confirmationDialog("Log out of Parsec on this device?", isPresented: $confirmLogout, titleVisibility: .visible) {
							Button("Log Out", role: .destructive) {
								dismiss()
								logout()
							}
						}
				}
			}
			.navigationTitle("Account")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { CloseToolbarItem { dismiss() } }
		}
	}
}

private struct PersonRow: View {
	let user: IdentifiableUserInfo
	let size: CGFloat

	var body: some View {
		HStack(spacing: 14) {
			AsyncImage(url: URL(string: "https://parsecusercontent.com/cors-resize-image/w=128,h=128,fit=crop,background=white,q=90,f=jpeg/avatars/\(user.id)/avatar")) { image in
				image.resizable().scaledToFill()
			} placeholder: {
				Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
			}
			.frame(width: size, height: size)
			.clipShape(.circle)
			.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 2) {
				Text(user.username).font(.headline)
				Text(verbatim: "#\(user.id)")
					.font(.subheadline)
					.foregroundStyle(.secondary)
			}
		}
	}
}
