// Library grid + import from PhotosPicker + open editor. Thumbnails are rendered (filter + frame) shots.
import SwiftUI
import PhotosUI
import UIKit

enum PhotoExport {
    static func saveToPhotos(_ image: UIImage) {
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
    }

    static func writeTempJPEG(_ image: UIImage) -> URL? {
        guard let data = image.jpegData(compressionQuality: 0.95) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pearl-\(UUID().uuidString).jpg")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var store: ShotStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Shot?
    @State private var pickerItem: PhotosPickerItem?

    private let cols = [GridItem(.adaptive(minimum: 110), spacing: 8)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.shots.isEmpty {
                    Text("No shots yet")
                        .foregroundStyle(.secondary)
                        .padding(.top, 80)
                }
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(store.shots) { shot in
                        Button { selected = shot } label: {
                            ZStack {
                                if let thumb = store.thumbnail(for: shot) {
                                    Image(uiImage: thumb).resizable().scaledToFit()
                                } else {
                                    Color.black.opacity(0.25)
                                        .aspectRatio(3.0 / 4.0, contentMode: .fit)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                store.delete(shot)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                if let img = store.rendered(shot: shot) {
                                    PhotoExport.saveToPhotos(img)
                                }
                            } label: {
                                Label("Save to Photos", systemImage: "square.and.arrow.down")
                            }
                        }
                    }
                }
                .padding(8)
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Image(systemName: "plus")
                    }
                }
            }
            .fullScreenCover(item: $selected) { shot in
                EditorView(shot: shot).environmentObject(store)
            }
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let item = newItem else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let ext = ShotStore.guessExtension(data)
                    let saved = store.add(originalData: data, ext: ext, shot: Shot())
                    pickerItem = nil
                    selected = saved
                } else {
                    pickerItem = nil
                }
            }
        }
    }
}
