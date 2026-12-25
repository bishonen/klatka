import KlatkaCore
import SwiftUI

/// How big and how smooth the file should be.
struct ExportView: View {
    @ObservedObject var model: Model
    let film: Project
    var body: some View {
        let p = film.sized(model.exportHeight, fps: model.exportRate)
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea().onTapGesture { model.choosingExport = false }
            VStack(alignment: .leading, spacing: 20) {
                HStack { Text("Export").font(Ink.serif(22)); Spacer(); Tool("xmark", "Close") { model.choosingExport = false } }
                Row("Picture") {
                    Picker("", selection: $model.exportHeight) { ForEach(Exporter.heights, id: \.self) { Text(verbatim: $0 == 2160 ? "4K" : "\($0)p").tag($0) } }.pickerStyle(.segmented).labelsHidden()
                }
                Row("Frames per second") {
                    Picker("", selection: $model.exportRate) { ForEach(Exporter.rates, id: \.self) { Text(verbatim: "\(Int($0))").tag($0) } }.pickerStyle(.segmented).labelsHidden()
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: "\(p.width) × \(p.height), about \(Exporter.bytes(p).formatted(.byteCount(style: .file)))").font(.system(size: 13, weight: .medium)).monospacedDigit()
                    Text(hint).font(.system(size: 12)).foregroundStyle(Ink.dim)
                }
                HStack { Spacer(); Button("Cancel") { model.choosingExport = false }; Button("Export…") { model.export() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent) }
            }.padding(26).frame(width: 440).background(Ink.panel).clipShape(.rect(cornerRadius: 10))
        }
    }
    private var hint: String {
        switch model.exportRate {
        case film.fps: "As the film was cut"
        case ..<film.fps: "Cuts move to the nearest frame, so they stay on the beat"
        default: "Smoother camera moves, a bigger file and a longer wait"
        }
    }
}
