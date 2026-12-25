import SwiftUI
import UniformTypeIdentifiers
import ChatCore

struct Composer: View {
    @Binding var draft: Draft
    @Binding var importing: Bool
    var typing: FocusState<Bool>.Binding
    let compact: Bool
    let service: Service
    let services: [Service]
    let running: Bool
    let palette: Palette
    let configure: (Service) -> Void
    let settings: () -> Void
    let send: () -> Void
    let stop: () -> Void
    @State private var error: String?
    @State private var targeted = false

    private var empty: Bool {
        draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.images.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            if !draft.images.isEmpty {
                HStack {
                    ForEach(draft.images.indices, id: \.self) { index in
                        Thumbnail(data: draft.images[index], size: compact ? 50 : 62)
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    draft.images.remove(at: index)
                                    error = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.7))
                                }.buttonStyle(.plain).help("移除图片")
                            }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            TextField("给墨问发消息…", text: $draft.text, axis: .vertical)
                .font(.system(size: compact ? 14 : 15)).textFieldStyle(.plain).lineLimit(compact ? 1...4 : 2...8)
                .padding(.horizontal, 5)
                .focused(typing)
                .onSubmit { if !empty && !running { send() } }
            HStack(spacing: 10) {
                Menu {
                    Button { importing = true } label: { Label("从电脑选择图片…", systemImage: "photo") }
                    Button {
                        add(NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage)
                    } label: { Label("粘贴图片", systemImage: "doc.on.clipboard") }
                } label: {
                    Image(systemName: "plus").font(.system(size: 15))
                        .frame(width: 32, height: 32).contentShape(Circle())
                        .overlay(Circle().strokeBorder(palette.rule))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 34)
                .accessibilityLabel("添加图片").help("选择或粘贴图片，最多 4 张")
                .disabled(draft.images.count >= 4)
                Menu {
                    ForEach(services, id: \.self) { item in
                        Button {
                            configure(item)
                        } label: {
                            let title = "\(item.displayName) · \(item.url?.host ?? "")"
                            if item == service { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        }
                    }
                    Divider()
                    Button("模型设置…", action: settings)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                        Text(service.displayName).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(.system(size: compact ? 12 : 13)).foregroundStyle(palette.muted)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: compact ? 176 : 230, alignment: .leading).disabled(running)
                    .help(service.endpoint)
                Spacer()
                Button(action: running ? stop : send) {
                    Image(systemName: running ? "stop.fill" : "arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: compact ? 32 : 37, height: compact ? 32 : 37)
                        .background(palette.fill, in: Circle())
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!running && empty)
                .accessibilityLabel(running ? "停止生成" : "发送消息")
                .help(running ? "停止生成" : "发送（⌘ ↩）")
            }.buttonStyle(.plain).font(.system(size: 15))
        }
        .padding(compact ? 11 : 16)
        .floatingSurface(compact ? 21 : 27)
        .overlay {
            RoundedRectangle(cornerRadius: compact ? 21 : 27, style: .continuous)
                .strokeBorder(palette.accent.opacity(targeted ? 0.9 : (typing.wrappedValue ? 0.35 : 0)))
                .allowsHitTesting(false)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): addFiles(urls)
            case .failure(let failure):
                if (failure as NSError).code != NSUserCancelledError { error = "无法打开图片。" }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, urls.allSatisfy({ $0.isFileURL }) else { return false }
            addFiles(urls)
            return true
        } isTargeted: { targeted = $0 }
    }

    private func addFiles(_ urls: [URL]) {
        error = nil
        for url in urls {
            guard draft.images.count < 4 else { error = "每条消息最多添加 4 张图片。"; break }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            add(NSImage(contentsOf: url))
            if error != nil { break }
        }
        typing.wrappedValue = true
    }

    private func add(_ image: NSImage?) {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            error = "未找到可用的图片。"
            return
        }
        let scale = min(1, 2048 / max(image.size.width, image.size.height))
        let size = NSSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let resized = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(rect: rect).fill()
            image.draw(in: rect)
            return true
        }
        guard let tiff = resized.tiffRepresentation,
              let data = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.82]),
              data.count <= 5 * 1024 * 1024 else {
            error = "无法转换图片或图片超过 5 MB。"
            return
        }
        draft.images.append(data)
        error = nil
    }
}

struct Thumbnail: View {
    let data: Data
    let size: CGFloat
    var ratio: CGFloat = 1
    @State private var preview = false
    var body: some View {
        if let image = NSImage(data: data) {
            Button { preview = true } label: {
                Image(nsImage: image).resizable().scaledToFill().frame(width: size, height: size / ratio)
                    .clipShape(RoundedRectangle(cornerRadius: size > 90 ? 14 : 9))
            }.buttonStyle(.plain).help("查看图片")
                .popover(isPresented: $preview) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 520, height: 420)
                }
        }
    }
}
