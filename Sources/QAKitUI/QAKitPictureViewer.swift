#if DEBUG
import SwiftUI
import UIKit

public struct QAKitPictureItem: Identifiable {
    public var id = UUID()
    public let title: String
    public let image: UIImage

    public init(id: UUID = UUID(), title: String, image: UIImage) {
        self.id = id
        self.title = title
        self.image = image
    }
}

public struct QAKitPictureViewer: View {
    public let pictures: [QAKitPictureItem]
    public var start: UUID?
    public var onPage: (UUID) -> Void
    public var onDelete: ((UUID) -> Void)?

    @State private var page: UUID?
    @Environment(\.dismiss) private var dismiss

    public init(
        pictures: [QAKitPictureItem],
        start: UUID? = nil,
        onPage: @escaping (UUID) -> Void = { _ in },
        onDelete: ((UUID) -> Void)? = nil
    ) {
        self.pictures = pictures
        self.start = start
        self.onPage = onPage
        self.onDelete = onDelete
    }

    private var title: String {
        let index = pictures.firstIndex { $0.id == page } ?? 0
        guard pictures.indices.contains(index) else { return "" }
        return pictures.count > 1 ? "\(pictures[index].title) \(index + 1) of \(pictures.count)" : pictures[index].title
    }

    public var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                ForEach(pictures) { picture in
                    Image(uiImage: picture.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(16)
                        .tag(Optional(picture.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: pictures.count > 1 ? .automatic : .never))
            .background(Color(.systemGroupedBackground))
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { page = page ?? start ?? pictures.first?.id }
            .onChange(of: page) { _, id in if let id { onPage(id) } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text(verbatim: "Close"))
                }
                if let onDelete {
                    ToolbarItem(placement: .destructiveAction) {
                        Button(role: .destructive) {
                            guard let current = page ?? pictures.first?.id,
                                  let index = pictures.firstIndex(where: { $0.id == current }) else { return }
                            let rest = pictures.filter { $0.id != current }
                            page = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
                            onDelete(current)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel(Text(verbatim: "Delete Screenshot"))
                        .accessibilityIdentifier("qaMarkup.deleteShot")
                    }
                }
            }
        }
    }
}
#endif
